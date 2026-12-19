package org.fitmesh.app

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.Source
import kotlinx.coroutines.tasks.await
import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

/** One item the organizer set up: a medicine (at one or more times) or an exercise (daily). */
internal data class PlanItem(val id: String, val kind: String, val name: String, val detail: String, val times: List<String>) {
    val isMedicine get() = kind == "medicine"
    val isRoutine get() = kind == "routine"
    /** Display order: medicines, exercises, routines (e.g. "Charge watch"). */
    val order get() = when (kind) { "medicine" -> 0; "exercise" -> 1; else -> 2 }
}

/** One tickable thing today: an item at one of its times (or the whole day, for an untimed exercise). */
internal data class Slot(val item: PlanItem, val time: String?) {
    val key get() = if (time == null) item.id else "${item.id}@$time"
    val title get() = item.name + if (item.detail.isNotBlank()) " · ${item.detail}" else ""
}

/**
 * Medicines and exercises checklist (trust based: they tick, we record when).
 *  - The plan is written by the organizer (devices/{uid}/plan/current) and cached here.
 *  - Ticks are stored locally per day first, then uploaded to devices/{uid}/checks/{yyyy-MM-dd}
 *    (retried by WorkManager when offline), so ticking always works instantly.
 *  - Each timed slot gets a reminder notification with a "Taken"/"Done" button, and one nudge
 *    30 minutes later if it's still not ticked.
 */
internal object Checklist {
    private const val CHANNEL = "reminders"
    private const val NAG_AFTER_MS = 30 * 60 * 1000L
    const val ACTION_REMIND = "org.fitmesh.app.REMIND"
    const val ACTION_DONE = "org.fitmesh.app.DONE"
    const val EXTRA_KEY = "key"
    const val EXTRA_DATE = "date"
    const val EXTRA_NAG = "nag"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences("fitmesh-checklist", 0)
    fun today(): String = LocalDate.now().toString()

    fun plan(ctx: Context): List<PlanItem> = try {
        val arr = JSONArray(prefs(ctx).getString("plan", "[]"))
        (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            val t = o.optJSONArray("times") ?: JSONArray()
            PlanItem(o.getString("id"), o.optString("kind", "medicine"), o.optString("name"), o.optString("detail"),
                (0 until t.length()).map { t.getString(it) }.filter { runCatching { LocalTime.parse(it) }.isSuccess }.sorted())
        }
    } catch (e: Exception) { emptyList() }

    fun slots(ctx: Context): List<Slot> = plan(ctx)
        .flatMap { item -> if (item.times.isEmpty()) listOf(Slot(item, null)) else item.times.map { Slot(item, it) } }
        .sortedWith(compareBy<Slot>({ it.time ?: "99:99" }, { it.item.order }, { it.item.name }))

    /** key → ISO time it was ticked, for that day. */
    fun done(ctx: Context, date: String): Map<String, String> = try {
        val o = JSONObject(prefs(ctx).getString("done-$date", "{}"))
        o.keys().asSequence().associateWith { o.getString(it) }
    } catch (e: Exception) { emptyMap() }

    fun setDone(ctx: Context, date: String, key: String, on: Boolean) {
        val map = done(ctx, date).toMutableMap()
        if (on) map[key] = ZonedDateTime.now().withNano(0).format(DateTimeFormatter.ISO_OFFSET_DATE_TIME) else map.remove(key)
        val p = prefs(ctx)
        val dirty = p.getStringSet("dirty", emptySet())!!.toMutableSet().apply { add(date) }
        p.edit().putString("done-$date", JSONObject(map as Map<*, *>).toString()).putStringSet("dirty", dirty).apply()
        ctx.getSystemService(NotificationManager::class.java).cancel(notifId(key))
        Log.i(TAG, "checklist tick on=$on") // never the item name
        enqueueUpload(ctx)
    }

    fun enqueueUpload(ctx: Context) {
        WorkManager.getInstance(ctx).enqueueUniqueWork("fitmesh-checks", ExistingWorkPolicy.REPLACE,
            OneTimeWorkRequestBuilder<ChecksWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .addTag("fitmesh").build())
    }

    /** Uploads days with unsent ticks. Returns false to retry later. */
    suspend fun upload(ctx: Context): Boolean {
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return true
        val p = prefs(ctx)
        val dirty = p.getStringSet("dirty", emptySet())!!.toSet()
        if (dirty.isEmpty()) return true
        return try {
            val device = firestore.collection("devices").document(uid)
            for (date in dirty) {
                device.collection("checks").document(date).set(mapOf(
                    "date" to date, "zone" to ZoneId.systemDefault().id,
                    "done" to done(ctx, date), "updatedAt" to FieldValue.serverTimestamp())).await()
            }
            val left = p.getStringSet("dirty", emptySet())!!.toMutableSet().apply { removeAll(dirty) }
            p.edit().putStringSet("dirty", left).apply()
            // Drop local ticks older than two weeks.
            val cutoff = LocalDate.now().minusDays(14).toString()
            p.all.keys.filter { it.startsWith("done-") && it.removePrefix("done-") < cutoff }.forEach { p.edit().remove(it).apply() }
            Log.i(TAG, "checklist uploaded days=${dirty.size}")
            true
        } catch (e: Exception) {
            Log.w(TAG, "checklist upload failed type=${e.javaClass.simpleName}")
            false
        }
    }

    /** Fetches the organizer's plan; reschedules reminders if it changed. */
    suspend fun pull(ctx: Context) {
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return
        try {
            val doc = firestore.collection("devices").document(uid).collection("plan").document("current").get(Source.SERVER).await()
            val items = (doc.get("items") as? List<*>).orEmpty().filterIsInstance<Map<*, *>>().map { m ->
                JSONObject().put("id", m["id"]).put("kind", m["kind"]).put("name", m["name"]).put("detail", m["detail"] ?: "")
                    .put("times", JSONArray((m["times"] as? List<*>).orEmpty()))
            }
            val json = JSONArray(items).toString()
            if (json != prefs(ctx).getString("plan", "[]")) {
                prefs(ctx).edit().putString("plan", json).apply()
                Log.i(TAG, "checklist plan updated items=${items.size}")
            }
            scheduleAll(ctx)
        } catch (e: Exception) {
            Log.w(TAG, "checklist plan fetch failed type=${e.javaClass.simpleName}")
        }
    }

    private fun notifId(key: String) = 1000 + (key.hashCode() and 0xffff)

    private fun pending(ctx: Context, key: String, nag: Boolean): PendingIntent =
        PendingIntent.getBroadcast(ctx, (if (nag) 200000 else 100000) + (key.hashCode() and 0xffff),
            Intent(ctx, ReminderReceiver::class.java).setAction(ACTION_REMIND).putExtra(EXTRA_KEY, key).putExtra(EXTRA_NAG, nag),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    /** Arms the next reminder for every timed slot (inexact but allowed in Doze; no special permission). */
    fun scheduleAll(ctx: Context) {
        val am = ctx.getSystemService(AlarmManager::class.java)
        val p = prefs(ctx)
        val old = p.getStringSet("armed", emptySet())!!
        val slots = slots(ctx).filter { it.time != null }
        val keys = slots.map { it.key }.toSet()
        (old - keys).forEach { am.cancel(pending(ctx, it, false)); am.cancel(pending(ctx, it, true)) }
        val now = LocalDateTime.now()
        for (s in slots) {
            var at = LocalDate.now().atTime(LocalTime.parse(s.time))
            if (!at.isAfter(now)) at = at.plusDays(1)
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli(), pending(ctx, s.key, false))
        }
        p.edit().putStringSet("armed", keys).apply()
    }

    fun remind(ctx: Context, key: String, nag: Boolean) {
        val slot = slots(ctx).firstOrNull { it.key == key } ?: return
        val date = today()
        if (!nag) scheduleAll(ctx) // re-arm tomorrow's
        if (key in done(ctx, date)) return
        if (!consent(ctx).getBoolean("allowed", false)) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Medicine and exercise reminders", NotificationManager.IMPORTANCE_HIGH))
        val open = PendingIntent.getActivity(ctx, 300000 + (key.hashCode() and 0xffff),
            Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val doneIntent = PendingIntent.getBroadcast(ctx, 400000 + (key.hashCode() and 0xffff),
            Intent(ctx, ReminderReceiver::class.java).setAction(ACTION_DONE).putExtra(EXTRA_KEY, key).putExtra(EXTRA_DATE, date),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val med = slot.item.isMedicine
        val n = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_popup_reminder)
            .setContentTitle(when { med -> "Time for your medicine"; slot.item.isRoutine -> "Reminder"; else -> "Time for your exercise" } + if (nag) " (again)" else "")
            .setContentText(slot.title)
            .setStyle(Notification.BigTextStyle().bigText(slot.title))
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, if (med) "✓ Taken" else "✓ Done", doneIntent).build())
            .setCategory(Notification.CATEGORY_REMINDER)
            .setAutoCancel(true).build()
        try { nm.notify(notifId(key), n); Log.i(TAG, "reminder shown nag=$nag") } catch (e: SecurityException) { Log.w(TAG, "reminder blocked") }
        if (!nag) ctx.getSystemService(AlarmManager::class.java)
            .setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, System.currentTimeMillis() + NAG_AFTER_MS, pending(ctx, key, true))
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getStringExtra(Checklist.EXTRA_KEY) ?: return
        when (intent.action) {
            Checklist.ACTION_REMIND -> Checklist.remind(context, key, intent.getBooleanExtra(Checklist.EXTRA_NAG, false))
            Checklist.ACTION_DONE -> Checklist.setDone(context, intent.getStringExtra(Checklist.EXTRA_DATE) ?: Checklist.today(), key, true)
        }
    }
}

class ChecksWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result =
        if (Checklist.upload(applicationContext)) Result.success() else if (runAttemptCount < 8) Result.retry() else Result.failure()
}
