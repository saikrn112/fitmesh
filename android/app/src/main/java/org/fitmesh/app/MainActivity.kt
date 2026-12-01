package org.fitmesh.app

import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.widget.*
import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.HealthConnectFeatures
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.SleepSessionRecord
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
internal fun consent(c: android.content.Context) = c.getSharedPreferences("fitmesh", 0)

/** Debug builds only: `adb shell am start -n org.fitmesh.app/.MainActivity --ez $EXTRA_SYNC_NOW true`. */
internal const val EXTRA_SYNC_NOW = "org.fitmesh.app.debug.SYNC_NOW"
/** Debug builds only: `--es org.fitmesh.app.debug.SYNTHETIC seed|clear` writes/deletes synthetic HC records. */
internal const val EXTRA_SYNTHETIC = "org.fitmesh.app.debug.SYNTHETIC"

private val FRIENDLY = mapOf(
    "NOT_APPROVED" to "Waiting for approval",
    "HC_UNAVAILABLE" to "Health Connect is not available on this phone",
    "PERMISSION_MISSING" to "Some health permissions are not granted",
    "BG_PERMISSION_MISSING" to "Background access is not granted",
    "FIRESTORE_DENIED" to "The family project refused the upload",
    "READ_FAILED" to "Could not read from Health Connect",
    "NETWORK_TIMEOUT" to "No internet connection",
    "NETWORK_UNAVAILABLE" to "No internet connection",
)

class MainActivity : ComponentActivity() {
    private lateinit var status: TextView
    private var refreshJob: Job? = null
    private var syncing = false
    private val request = registerForActivityResult(PermissionController.createRequestPermissionResultContract()) { refresh() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val layout = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(32,48,32,32) }
        status = TextView(this).apply { textSize = 18f }
        layout.addView(status)
        fun button(label: String, action: () -> Unit) {
            layout.addView(Button(this).apply { text = label; setOnClickListener { action() } })
        }
        button("Agree and register") { consent(this).edit().putBoolean("allowed", true).commit(); refresh() }
        button("Grant health permissions") {
            if (!consent(this).getBoolean("allowed", false)) return@button
            if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) {
                status.text = "Health Connect is not available or needs an update on this phone."
                Log.w(TAG, "grant: HC sdk=${sdkStatusName(HealthConnectClient.getSdkStatus(this))}")
                return@button
            }
            val client = HealthConnectClient.getOrCreate(this)
            val permissions = metrics.toMutableSet()
            if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(BG)
            if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_HISTORY) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(HISTORY)
            if (BuildConfig.DEBUG) permissions.addAll(DebugData.writePermissions)
            request.launch(permissions)
        }
        button("Sync now") { syncNow() }
        button("Stop sharing") {
            consent(this).edit().putBoolean("allowed", false).commit()
            WorkManager.getInstance(this).cancelAllWorkByTag("fitmesh")
            FirebaseAuth.getInstance().signOut()
            refresh()
        }
        if (BuildConfig.DEBUG) {
            button("DEBUG: write synthetic test data") { synthetic("seed") }
            button("DEBUG: delete synthetic test data") { synthetic("clear") }
        }
        setContentView(layout)
        refresh()
        handleDebugIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDebugIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        if (refreshJob?.isActive != true) refresh()
    }

    private fun handleDebugIntent(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        intent.getStringExtra(EXTRA_SYNTHETIC)?.let { op ->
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
        if (!BuildConfig.DEBUG) return
        if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) { Log.w(TAG, "debug synthetic $op error code=HC_UNAVAILABLE"); return }
        lifecycleScope.launch {
            val code = when (op) {
                "seed" -> DebugData.seed(this@MainActivity)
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
        lifecycleScope.launch {
            try {
                refreshJob?.join() // make sure anonymous sign-in has finished
                status.append("\n\nSyncing…")
                Sync.run(this@MainActivity, manual = true)
            } finally {
                syncing = false
                refresh()
            }
        }
    }

    private fun refresh() {
        refreshJob = lifecycleScope.launch { refreshNow() }
    }

    private suspend fun refreshNow() {
        val prefs = consent(this)
        if (!prefs.getBoolean("allowed", false)) {
            status.text = "FitMesh shares your steps, sleep and sync diagnostics with the operator of this family's Firebase project. Only agree if you understand and accept this. Stop sharing at any time; ask the operator to delete previously uploaded records."
            return
        }
        try {
            val auth = FirebaseAuth.getInstance()
            val uid = (auth.currentUser ?: auth.signInAnonymously().await().user ?: error("No UID")).uid
            val enrollment = firestore.collection("enrollments").document(uid)
            if (!enrollment.get(Source.SERVER).await().exists()) enrollment.set(mapOf("version" to BuildConfig.VERSION_NAME, "createdAt" to FieldValue.serverTimestamp())).await()
            val approved = try {
                firestore.collection("devices").document(uid).get(Source.SERVER).await().getBoolean("enabled") == true
            } catch (e: Exception) { Log.w(TAG, "approval check failed type=${e.javaClass.simpleName}"); null }

            val sdk = HealthConnectClient.getSdkStatus(this)
            val client = if (sdk == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(this) else null
            val granted = client?.permissionController?.getGrantedPermissions() ?: emptySet()
            val bgFeature = client?.features?.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE
            // Booleans only; parsed by scripts/hc_status.sh.
            Log.i(TAG, "hc_status sdk=${sdkStatusName(sdk)} steps=${STEPS in granted} sleep=${SLEEP in granted} background=${BG in granted} history=${HISTORY in granted} bgFeature=$bgFeature approved=$approved")
            if (BuildConfig.DEBUG) Log.i(TAG, "debug uid=$uid")

            val headline = when (approved) {
                true -> "Sharing is on."
                false -> "Waiting for your family organizer to approve this phone."
                null -> "Couldn't check approval. Check the internet connection."
            }
            fun yn(b: Boolean) = if (b) "yes" else "no"
            val last = prefs.getLong("lastSuccessMillis", 0L)
            val lastText = if (last == 0L) "never" else DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(last))
            val problem = prefs.getString("lastError", null)?.takeIf { it != "NOT_APPROVED" }?.let { "\nLast sync problem: " + (FRIENDLY[it] ?: it) } ?: ""
            status.text = headline +
                "\n\nPhone ID: " + uid.takeLast(8) +
                "\nSteps: " + yn(STEPS in granted) + "   Sleep: " + yn(SLEEP in granted) + "   Background: " + yn(BG in granted) +
                "\nLast successful sync: " + lastText + problem
            schedule()
        } catch (e: Exception) {
            Log.w(TAG, "refresh failed type=${e.javaClass.simpleName}")
            status.text = "Registration or permission check failed. Check internet and project setup."
        }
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
        setContentView(TextView(this).apply { text = "FitMesh reads steps and sleep to share with your approved family operator. Stop sharing in FitMesh or revoke access in Health Connect. Contact your operator to delete cloud records."; setPadding(32,32,32,32) })
    }
}
