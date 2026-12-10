package org.fitmesh.app

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager

/**
 * Run journal: detects background runs that started but never finished (the OS killed the app).
 * A marker is written when a run starts and cleared when it ends; a marker found at the next start
 * means the previous run was interrupted.
 */
internal object RunJournal {
    /** Returns true if the previous run was interrupted. */
    fun begin(ctx: Context, trigger: String): Boolean {
        val p = consent(ctx)
        val interrupted = p.getLong("runStartedAt", 0L) != 0L
        p.edit().apply {
            if (interrupted) {
                putInt("interruptedCount", p.getInt("interruptedCount", 0) + 1)
                putLong("lastInterruptedMillis", System.currentTimeMillis())
            }
            putLong("runStartedAt", System.currentTimeMillis())
            putString("runTrigger", trigger)
        }.commit() // must survive an immediate kill
        if (interrupted) Log.w(TAG, "previous run was interrupted (process killed mid-sync)")
        return interrupted
    }

    fun end(ctx: Context) { consent(ctx).edit().remove("runStartedAt").commit() }

    fun interruptedCount(ctx: Context) = consent(ctx).getInt("interruptedCount", 0)

    /** Android's background category for FitMesh; RARE/RESTRICTED mean long delays between runs. */
    fun standbyBucket(ctx: Context): String = when (val b = ctx.getSystemService(UsageStatsManager::class.java).appStandbyBucket) {
        UsageStatsManager.STANDBY_BUCKET_ACTIVE -> "ACTIVE"
        UsageStatsManager.STANDBY_BUCKET_WORKING_SET -> "WORKING_SET"
        UsageStatsManager.STANDBY_BUCKET_FREQUENT -> "FREQUENT"
        UsageStatsManager.STANDBY_BUCKET_RARE -> "RARE"
        45 -> "RESTRICTED" // STANDBY_BUCKET_RESTRICTED (API 30)
        5 -> "EXEMPTED"
        else -> "B$b"
    }
}

/**
 * Watchdog, independent of the WorkManager sync job: an alarm every ~6 h checks when the last
 * successful upload happened. If it's over 3 h old it queues an extra sync; if over 12 h old it asks
 * the participant for one tap ("FitMesh needs a tap to stay connected"), which syncs in the
 * foreground (which Android doesn't defer) and shows the fix card if a setting is off.
 */
internal object Watchdog {
    private const val EVERY_MS = 6 * 3600 * 1000L
    private const val KICK_AFTER_MS = 3 * 3600 * 1000L
    private const val NOTIFY_AFTER_MS = 12 * 3600 * 1000L
    private const val NOTIFY_EVERY_MS = 12 * 3600 * 1000L
    private const val CHANNEL = "needs-attention"
    const val EXTRA_FOREGROUND_SYNC = "org.fitmesh.app.FOREGROUND_SYNC"

    fun schedule(ctx: Context) {
        val am = ctx.getSystemService(AlarmManager::class.java)
        val pi = PendingIntent.getBroadcast(ctx, 10, Intent(ctx, WatchdogReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        // Inexact, allowed in Doze; no special permission needed. Re-armed on every fire.
        am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + EVERY_MS, pi)
    }

    fun check(ctx: Context) {
        val prefs = consent(ctx)
        if (!prefs.getBoolean("allowed", false)) return
        val last = prefs.getLong("lastSuccessMillis", 0L)
        if (last == 0L) return // setup not finished yet
        val age = System.currentTimeMillis() - last
        Log.i(TAG, "watchdog lastUploadAgeMin=${age / 60000} bucket=${RunJournal.standbyBucket(ctx)}")
        if (age > KICK_AFTER_MS) {
            WorkManager.getInstance(ctx).enqueueUniqueWork("fitmesh-watchdog", ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<SyncWorker>()
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .addTag("fitmesh").build())
        }
        if (age > NOTIFY_AFTER_MS && System.currentTimeMillis() - prefs.getLong("lastWatchdogNotice", 0) > NOTIFY_EVERY_MS) {
            prefs.edit().putLong("lastWatchdogNotice", System.currentTimeMillis()).apply()
            notifyNeedsTap(ctx)
        }
    }

    private const val WATCH_STALE_MS = 6 * 3600 * 1000L

    /**
     * Uploads work but the newest step record is old: the watch isn't syncing to the phone (flat
     * battery, out of range, watch app stopped). Daytime only, at most every 6 h.
     */
    fun checkWatch(ctx: Context, newestSteps: java.time.Instant?) {
        if (newestSteps == null) return
        val age = System.currentTimeMillis() - newestSteps.toEpochMilli()
        val hour = java.time.LocalTime.now().hour
        if (age < WATCH_STALE_MS || hour < 9 || hour >= 21) return
        val prefs = consent(ctx)
        if (System.currentTimeMillis() - prefs.getLong("lastWatchNotice", 0) < WATCH_STALE_MS) return
        prefs.edit().putLong("lastWatchNotice", System.currentTimeMillis()).apply()
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Needs attention", NotificationManager.IMPORTANCE_HIGH))
        val since = java.time.format.DateTimeFormatter.ofLocalizedTime(java.time.format.FormatStyle.SHORT)
            .format(newestSteps.atZone(java.time.ZoneId.systemDefault()))
        val n = android.app.Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_warning)
            .setContentTitle("Your watch hasn't synced since $since")
            .setContentText("Charge the watch, wear it, and keep it near this phone.")
            .setStyle(android.app.Notification.BigTextStyle().bigText("Charge the watch, wear it, and keep it near this phone. Opening the watch app on the phone also helps."))
            .setAutoCancel(true).build()
        try { nm.notify(13, n); Log.i(TAG, "watch stale notice shown ageMin=${age / 60000}") } catch (e: SecurityException) { }
    }

    private fun notifyNeedsTap(ctx: Context) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Needs attention", NotificationManager.IMPORTANCE_HIGH))
        val open = PendingIntent.getActivity(ctx, 11,
            Intent(ctx, MainActivity::class.java).putExtra(EXTRA_FOREGROUND_SYNC, true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = android.app.Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync_noanim)
            .setContentTitle("FitMesh needs a tap")
            .setContentText("Tap once so your family stays updated.")
            .setContentIntent(open).setAutoCancel(true).build()
        try { nm.notify(12, n); Log.i(TAG, "watchdog notice shown") } catch (e: SecurityException) { Log.w(TAG, "watchdog notice blocked") }
    }
}

/** Alarm, boot and app-update entry point for the watchdog. */
class WatchdogReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Watchdog.schedule(context) // re-arm first
        Checklist.scheduleAll(context) // alarms don't survive reboots
        Watchdog.check(context)
    }
}
