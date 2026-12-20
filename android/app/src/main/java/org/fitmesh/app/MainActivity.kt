package org.fitmesh.app

import android.Manifest
import android.app.AlertDialog
import android.content.pm.PackageManager
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.HealthConnectFeatures
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.lifecycle.lifecycleScope
import androidx.work.*
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.Source
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import java.text.DateFormat
import java.util.Date
import java.util.concurrent.TimeUnit

internal const val BG = "android.permission.health.READ_HEALTH_DATA_IN_BACKGROUND"
internal const val HISTORY = "android.permission.health.READ_HEALTH_DATA_HISTORY"
internal val metrics = setOf(HealthPermission.getReadPermission(StepsRecord::class), HealthPermission.getReadPermission(SleepSessionRecord::class))
/** Optional: heart rate (drawn over the sleep timeline; shows whether the watch was on during gaps). */
internal val HEART = HealthPermission.getReadPermission(androidx.health.connect.client.records.HeartRateRecord::class)
internal fun consent(c: android.content.Context) = c.getSharedPreferences("fitmesh", 0)

/** Debug builds only: `adb shell am start -n org.fitmesh.app/.MainActivity --ez $EXTRA_SYNC_NOW true`. */
internal const val EXTRA_SYNC_NOW = "org.fitmesh.app.debug.SYNC_NOW"
/** Debug builds only: `--es org.fitmesh.app.debug.SYNTHETIC seed|clear` writes/deletes synthetic HC records. */
internal const val EXTRA_SYNTHETIC = "org.fitmesh.app.debug.SYNTHETIC"

/** Participant-facing wording for sync error codes. */
private val FRIENDLY = mapOf(
    "HC_UNAVAILABLE" to "Health Connect isn't available on this phone.",
    "PERMISSION_MISSING" to "Some health access is turned off. Tap “Allow health access”.",
    "BG_PERMISSION_MISSING" to "Background access is off, so syncing only happens while the app is open.",
    "FIRESTORE_DENIED" to "Your organizer's project refused the upload. Tell your organizer.",
    "READ_FAILED" to "Couldn't read from Health Connect. Try again later.",
    "HC_RATE_LIMITED" to "Health Connect asked FitMesh to slow down. It will try again automatically.",
    "NETWORK_TIMEOUT" to "No internet connection. It will try again automatically.",
    "NETWORK_UNAVAILABLE" to "No internet connection. It will try again automatically.",
    "UPLOAD_FAILED" to "Upload didn't finish. It will try again automatically.",
    "STOPPED_BY_PARTICIPANT" to "Sharing was stopped on this phone.",
    "QUOTA_EXCEEDED" to "The family project is busy today. It will catch up automatically.",
)

private enum class Approval { APPROVED, PENDING, UNKNOWN }

class MainActivity : ComponentActivity() {
    private var refreshJob: Job? = null
    private var syncing = false
    private var installAfterPermission = false
    private val notifPermission = registerForActivityResult(androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) { }
    private val request = registerForActivityResult(PermissionController.createRequestPermissionResultContract()) { refresh() }

    private val consentCard by lazy { findViewById<LinearLayout>(R.id.consentCard) }
    private val statusCard by lazy { findViewById<LinearLayout>(R.id.statusCard) }
    private val permsCard by lazy { findViewById<LinearLayout>(R.id.permsCard) }
    private val statusTitle by lazy { findViewById<TextView>(R.id.statusTitle) }
    private val statusDetail by lazy { findViewById<TextView>(R.id.statusDetail) }
    private val phoneId by lazy { findViewById<TextView>(R.id.phoneId) }
    private val lastSync by lazy { findViewById<TextView>(R.id.lastSync) }
    private val problem by lazy { findViewById<TextView>(R.id.problem) }
    private val grant by lazy { findViewById<Button>(R.id.grant) }
    private val grantHint by lazy { findViewById<TextView>(R.id.grantHint) }
    private val syncButton by lazy { findViewById<Button>(R.id.syncNow) }
    private val stopButton by lazy { findViewById<Button>(R.id.stopSharing) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        findViewById<TextView>(R.id.footer).text = getString(R.string.footer) + "\nv" + BuildConfig.VERSION_NAME

        findViewById<Button>(R.id.agree).setOnClickListener {
            consent(this).edit().putBoolean("allowed", true).commit()
            refresh()
        }
        grant.setOnClickListener { requestHealthPermissions() }
        syncButton.setOnClickListener { syncNow() }
        findViewById<Button>(R.id.installUpdate).setOnClickListener { startUpdateInstall() }
        stopButton.setOnClickListener { confirmStop() }
        if (BuildConfig.DEV_TOOLS) {
            findViewById<View>(R.id.debugSection).visibility = View.VISIBLE
            findViewById<Button>(R.id.debugSeed).setOnClickListener { synthetic("seed") }
            findViewById<Button>(R.id.debugClear).setOnClickListener { synthetic("clear") }
        }
        refresh()
        Watchdog.schedule(this)
        handleDebugIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDebugIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        renderChecklist() // instant, from the local copy; refresh() pulls plan changes
        if (refreshJob?.isActive != true) refresh()
        // Back from "Install unknown apps": continue the update the user started.
        if (installAfterPermission && packageManager.canRequestPackageInstalls()) { installAfterPermission = false; Updater.install(this) }
        show(findViewById(R.id.installUpdate), visible = Updater.readyApk(this) != null)
        lifecycleScope.launch { Updater.checkAndPrepare(this@MainActivity) }
    }

    private fun startUpdateInstall() {
        if (Updater.readyApk(this) == null) return
        if (!packageManager.canRequestPackageInstalls()) installAfterPermission = true
        Updater.install(this)
    }

    /** Android 13+: notifications are how an unattended phone says "update ready". Ask once. */
    private fun askNotificationsOnce() {
        if (android.os.Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        val prefs = consent(this)
        if (prefs.getBoolean("askedNotifications", false)) return
        prefs.edit().putBoolean("askedNotifications", true).apply()
        notifPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun requestHealthPermissions() {
        if (!consent(this).getBoolean("allowed", false)) return
        if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) {
            Log.w(TAG, "grant: HC sdk=${sdkStatusName(HealthConnectClient.getSdkStatus(this))}")
            Toast.makeText(this, R.string.status_hc_missing_detail, Toast.LENGTH_LONG).show()
            return
        }
        val client = HealthConnectClient.getOrCreate(this)
        val permissions = (metrics + HEART).toMutableSet()
        if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(BG)
        if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_HISTORY) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(HISTORY)
        if (BuildConfig.DEV_TOOLS) permissions.addAll(DebugData.writePermissions)
        request.launch(permissions)
    }

    private fun confirmStop() {
        AlertDialog.Builder(this)
            .setTitle(R.string.stop_confirm_title)
            .setMessage(R.string.stop_confirm_body)
            .setNegativeButton(R.string.cancel, null)
            .setPositiveButton(R.string.stop_confirm_yes) { _, _ -> lifecycleScope.launch { stopSharing() } }
            .show()
    }

    private suspend fun stopSharing() {
        // Tell the organizer why this phone goes quiet (best effort, short timeout), then stop.
        FirebaseAuth.getInstance().currentUser?.uid?.let { uid ->
            try {
                kotlinx.coroutines.withTimeout(8_000) {
                    firestore.collection("devices").document(uid).collection("status").document("current")
                        .set(mapOf("lastError" to "STOPPED_BY_PARTICIPANT", "lastErrorAt" to FieldValue.serverTimestamp(),
                            "heartbeat" to FieldValue.serverTimestamp()), com.google.firebase.firestore.SetOptions.merge()).await()
                }
            } catch (e: Exception) { Log.w(TAG, "stop notice not sent type=${e.javaClass.simpleName}") }
        }
        run {
                // A restart signs in as a new identity, so its history must be backfilled again.
                consent(this).edit().putBoolean("allowed", false).remove("backfillOldest").remove("lastSuccessMillis").commit()
                getSharedPreferences("fitmesh-uploads", 0).edit().clear().apply()
                WorkManager.getInstance(this).cancelAllWorkByTag("fitmesh")
                FirebaseAuth.getInstance().signOut()
                Log.i(TAG, "sharing stopped by user")
                refresh()
        }
    }

    private fun handleDebugIntent(intent: Intent?) {
        // Watchdog notification tapped: sync now in the foreground (not subject to background limits).
        if (intent?.getBooleanExtra(Watchdog.EXTRA_FOREGROUND_SYNC, false) == true) {
            intent.removeExtra(Watchdog.EXTRA_FOREGROUND_SYNC)
            Log.i(TAG, "foreground sync from watchdog notice")
            syncNow()
        }
        if (intent?.getBooleanExtra(Updater.EXTRA_INSTALL, false) == true) {
            intent.removeExtra(Updater.EXTRA_INSTALL)
            startUpdateInstall()
        }
        if (!BuildConfig.DEBUG || intent == null) return
        // Debug only: pretend the last upload was 13 h ago and run the watchdog (shows its notice).
        if (intent.getBooleanExtra("org.fitmesh.app.debug.WATCHDOG_TEST", false)) {
            intent.removeExtra("org.fitmesh.app.debug.WATCHDOG_TEST")
            consent(this).edit().putLong("lastSuccessMillis", System.currentTimeMillis() - 13 * 3600_000L)
                .remove("lastWatchdogNotice").apply()
            Watchdog.check(this)
        }
        if (BuildConfig.DEV_TOOLS) intent.getStringExtra(EXTRA_SYNTHETIC)?.let { op ->
            intent.removeExtra(EXTRA_SYNTHETIC)
            Log.i(TAG, "debug synthetic requested op=$op")
            synthetic(op)
        }
        if (intent.getBooleanExtra(EXTRA_SYNC_NOW, false)) {
            intent.removeExtra(EXTRA_SYNC_NOW)
            Log.i(TAG, "debug sync requested")
            syncNow()
        }
    }

    private fun synthetic(op: String) {
        if (!BuildConfig.DEV_TOOLS) return
        if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) { Log.w(TAG, "debug synthetic $op error code=HC_UNAVAILABLE"); return }
        lifecycleScope.launch {
            val code = when (op) {
                "seed" -> DebugData.seed(this@MainActivity)
                "seed-stale" -> DebugData.clear(this@MainActivity) ?: DebugData.seed(this@MainActivity, skipDays = 1)
                "clear" -> DebugData.clear(this@MainActivity)
                else -> "UNKNOWN_OP"
            }
            Toast.makeText(this@MainActivity, "Synthetic $op: " + (code ?: "done"), Toast.LENGTH_SHORT).show()
        }
    }

    /** Manual sync runs here in the visible activity, so Health Connect treats it as a foreground read. */
    private fun syncNow() {
        if (!consent(this).getBoolean("allowed", false) || syncing) return
        syncing = true
        syncButton.isEnabled = false
        syncButton.setText(R.string.syncing)
        lifecycleScope.launch {
            var code: String? = "UNEXPECTED"
            try {
                refreshJob?.join() // make sure anonymous sign-in has finished
                code = Sync.run(this@MainActivity, manual = true)
            } finally {
                syncing = false
                syncButton.isEnabled = true
                syncButton.setText(R.string.sync_now)
                if (code == null) Toast.makeText(this@MainActivity, R.string.sync_done, Toast.LENGTH_SHORT).show()
                refresh()
            }
        }
    }

    private fun refresh() {
        refreshJob = lifecycleScope.launch { refreshNow() }
    }

    private fun show(vararg views: View, visible: Boolean) = views.forEach { it.visibility = if (visible) View.VISIBLE else View.GONE }

    private fun setStatus(symbol: String, colorRes: Int, title: Int, detail: Int) {
        statusTitle.text = "$symbol  ${getString(title)}"
        statusTitle.setTextColor(getColor(colorRes))
        statusDetail.setText(detail)
    }

    private fun permRow(view: TextView, label: Int, on: Boolean) {
        view.text = (if (on) "✓  " else "✗  ") + getString(label)
        view.setTextColor(getColor(if (on) R.color.text_primary else R.color.critical))
    }

    private suspend fun refreshNow() {
        val prefs = consent(this)
        val consented = prefs.getBoolean("allowed", false)
        show(consentCard, visible = !consented)
        show(statusCard, permsCard, syncButton, stopButton, visible = consented)
        if (!consented) return
        try {
            val auth = FirebaseAuth.getInstance()
            val uid = (auth.currentUser ?: auth.signInAnonymously().await().user ?: error("No UID")).uid
            phoneId.text = uid.takeLast(8)
            val enrollment = firestore.collection("enrollments").document(uid)
            if (!enrollment.get(Source.SERVER).await().exists()) enrollment.set(mapOf("version" to BuildConfig.VERSION_NAME, "createdAt" to FieldValue.serverTimestamp())).await()
            val approval = try {
                if (firestore.collection("devices").document(uid).get(Source.SERVER).await().getBoolean("enabled") == true) Approval.APPROVED else Approval.PENDING
            } catch (e: Exception) { Log.w(TAG, "approval check failed type=${e.javaClass.simpleName}"); Approval.UNKNOWN }

            val sdk = HealthConnectClient.getSdkStatus(this)
            val client = if (sdk == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(this) else null
            val granted = client?.permissionController?.getGrantedPermissions() ?: emptySet()
            val bgFeature = client?.features?.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE
            val historyFeature = client?.features?.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_HISTORY) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE
            // Booleans only; parsed by scripts/hc_status.sh.
            Log.i(TAG, "hc_status sdk=${sdkStatusName(sdk)} steps=${STEPS in granted} sleep=${SLEEP in granted} background=${BG in granted} history=${HISTORY in granted} bgFeature=$bgFeature approved=${approval == Approval.APPROVED}")
            if (BuildConfig.DEBUG) Log.i(TAG, "debug uid=$uid")

            when {
                client == null -> setStatus("⚠", R.color.critical, R.string.status_failed, R.string.status_hc_missing_detail)
                approval == Approval.APPROVED -> setStatus("✓", R.color.good, R.string.status_on, R.string.status_on_detail)
                approval == Approval.PENDING -> setStatus("⏳", R.color.warning, R.string.status_waiting, R.string.status_waiting_detail)
                else -> setStatus("⚠", R.color.warning, R.string.status_unknown, R.string.status_unknown_detail)
            }
            val last = prefs.getLong("lastSuccessMillis", 0L)
            lastSync.text = if (last == 0L) getString(R.string.never) else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(last))
            val error = prefs.getString("lastError", null)?.takeIf { it != "NOT_APPROVED" }
            problem.text = error?.let { "⚠  " + (FRIENDLY[it] ?: "Last sync had a problem ($it).") }
            show(problem, visible = error != null)

            permRow(findViewById(R.id.permSteps), R.string.perm_steps, STEPS in granted)
            permRow(findViewById(R.id.permSleep), R.string.perm_sleep, SLEEP in granted)
            permRow(findViewById(R.id.permBackground), R.string.perm_background, BG in granted)
            permRow(findViewById(R.id.permHistory), R.string.perm_history, HISTORY in granted)
            permRow(findViewById(R.id.permHeart), R.string.perm_heart, HEART in granted)
            show(findViewById(R.id.permBackground), visible = bgFeature)
            show(findViewById(R.id.permHistory), visible = historyFeature)
            val missing = STEPS !in granted || SLEEP !in granted || HEART !in granted || (bgFeature && BG !in granted) || (historyFeature && HISTORY !in granted)
            show(grant, grantHint, visible = client != null && missing)
            show(syncButton, visible = approval == Approval.APPROVED && client != null)
            schedule()
            if (approval == Approval.APPROVED) { Checklist.pull(this); Checklist.upload(this); renderChecklist() }
            askNotificationsOnce()
            renderFixCard()
            // Just approved and never synced: sync right away instead of waiting for the background run.
            if (approval == Approval.APPROVED && client != null && STEPS in granted && last == 0L && !syncing) {
                Log.i(TAG, "first sync after approval")
                syncNow()
            }
        } catch (e: Exception) {
            Log.w(TAG, "refresh failed type=${e.javaClass.simpleName}")
            setStatus("⚠", R.color.critical, R.string.status_failed, R.string.status_failed_detail)
            phoneId.text = "—"
            show(permsCard, syncButton, visible = false)
        }
    }

    /** Big tick boxes for today's medicines and exercises. Tapping again undoes a mistaken tick. */
    private fun renderChecklist() {
        val card = findViewById<LinearLayout>(R.id.checklistCard)
        val slots = Checklist.slots(this)
        val consented = consent(this).getBoolean("allowed", false)
        show(card, visible = consented && slots.isNotEmpty())
        if (!consented || slots.isEmpty()) return
        val date = Checklist.today()
        val done = Checklist.done(this, date)
        val list = findViewById<LinearLayout>(R.id.checklistItems)
        list.removeAllViews()
        val timeFmt = java.time.format.DateTimeFormatter.ofLocalizedTime(java.time.format.FormatStyle.SHORT)
        for ((order, group) in slots.groupBy { it.item.order }.toSortedMap()) {
            val medicine = order == 0
            list.addView(TextView(this, null, 0, R.style.Label).apply {
                setText(when (order) { 0 -> R.string.medicines; 1 -> R.string.exercises; else -> R.string.routines })
                layoutParams = LinearLayout.LayoutParams(-2, -2).apply { topMargin = (14 * resources.displayMetrics.density).toInt() }
            })
            for (slot in group) {
                val tickedAt = done[slot.key]?.let { runCatching { java.time.OffsetDateTime.parse(it) }.getOrNull() }
                val time = slot.time?.let { timeFmt.format(java.time.LocalTime.parse(it)) }
                list.addView(android.widget.CheckBox(this).apply {
                    isChecked = tickedAt != null
                    textSize = 19f
                    minHeight = (60 * resources.displayMetrics.density).toInt()
                    setTextColor(getColor(R.color.text_primary))
                    text = buildString {
                        if (time != null) append("$time  ·  ")
                        append(slot.title)
                        if (tickedAt != null) append("\n✓ ${if (medicine) "Taken" else "Done"} at ${timeFmt.format(tickedAt.toLocalTime())}")
                    }
                    setPadding(paddingLeft + (8 * resources.displayMetrics.density).toInt(), 12, 0, 12)
                    setOnClickListener { Checklist.setDone(this@MainActivity, date, slot.key, isChecked); renderChecklist() }
                })
            }
        }
        findViewById<TextView>(R.id.checklistProgress).text = "${slots.count { it.key in done }} of ${slots.size} done"
    }

    private fun renderFixCard() = lifecycleScope.launch {
        val issues = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { PhoneHealth.issues(this@MainActivity) }
        val list = findViewById<LinearLayout>(R.id.fixList)
        list.removeAllViews()
        for (issue in issues) {
            list.addView(Button(this@MainActivity, null, 0, R.style.TextButton).apply {
                text = "→  " + issue.title
                textAlignment = View.TEXT_ALIGNMENT_VIEW_START
                setOnClickListener {
                    if (issue == PhoneHealth.Issue.NOTIFICATIONS && android.os.Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                        !consent(this@MainActivity).getBoolean("askedNotifications2", false)) {
                        consent(this@MainActivity).edit().putBoolean("askedNotifications2", true).apply()
                        notifPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
                    } else {
                        try { startActivity(PhoneHealth.fixIntent(this@MainActivity, issue)) }
                        catch (e: Exception) { startActivity(PhoneHealth.fixIntent(this@MainActivity, PhoneHealth.Issue.BATTERY)) }
                    }
                }
            })
        }
        show(findViewById(R.id.fixCard), visible = issues.isNotEmpty())
    }

    private fun schedule() {
        val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        WorkManager.getInstance(this).enqueueUniquePeriodicWork("fitmesh-periodic", ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<SyncWorker>(30, TimeUnit.MINUTES).setConstraints(constraints).addTag("fitmesh").build())
    }
}

class PrivacyActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(android.widget.ScrollView(this).apply {
            fitsSystemWindows = true
            addView(TextView(this@PrivacyActivity).apply {
                setText(R.string.privacy_body)
                textSize = 17f
                setPadding(56, 56, 56, 56)
                setTextColor(getColor(R.color.text_primary))
            })
        })
    }
}
