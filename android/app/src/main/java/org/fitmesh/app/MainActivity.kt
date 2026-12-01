package org.fitmesh.app

import android.os.Bundle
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
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.FieldValue
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await
import java.util.concurrent.TimeUnit

internal const val BG = "android.permission.health.READ_HEALTH_DATA_IN_BACKGROUND"
internal const val HISTORY = "android.permission.health.READ_HEALTH_DATA_HISTORY"
internal val metrics = setOf(HealthPermission.getReadPermission(StepsRecord::class), HealthPermission.getReadPermission(SleepSessionRecord::class))
internal fun consent(c: android.content.Context) = c.getSharedPreferences("fitmesh", 0)

class MainActivity : ComponentActivity() {
    private lateinit var status: TextView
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
            if (HealthConnectClient.getSdkStatus(this) != HealthConnectClient.SDK_AVAILABLE) return@button
            val client = HealthConnectClient.getOrCreate(this)
            val permissions = metrics.toMutableSet()
            if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_IN_BACKGROUND) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(BG)
            if (client.features.getFeatureStatus(HealthConnectFeatures.FEATURE_READ_HEALTH_DATA_HISTORY) == HealthConnectFeatures.FEATURE_STATUS_AVAILABLE) permissions.add(HISTORY)
            request.launch(permissions)
        }
        button("Sync now") { if (consent(this).getBoolean("allowed", false)) schedule(true) }
        button("Stop sharing") {
            consent(this).edit().putBoolean("allowed", false).commit()
            WorkManager.getInstance(this).cancelAllWorkByTag("fitmesh")
            FirebaseAuth.getInstance().signOut()
            refresh()
        }
        setContentView(layout)
        refresh()
    }
    private fun refresh() = lifecycleScope.launch {
        if (!consent(this@MainActivity).getBoolean("allowed", false)) {
            status.text = "FitMesh shares your steps, sleep and sync diagnostics with the operator of this family's Firebase project. Only agree if you understand and accept this. Stop sharing at any time; ask the operator to delete previously uploaded records."
            return@launch
        }
        try {
            val auth = FirebaseAuth.getInstance()
            val uid = (auth.currentUser ?: auth.signInAnonymously().await().user ?: error("No UID")).uid
            val db = FirebaseFirestore.getInstance()
            val enrollment = db.collection("enrollments").document(uid)
            if (!enrollment.get(com.google.firebase.firestore.Source.SERVER).await().exists()) enrollment.set(mapOf("version" to "0.1.0", "createdAt" to FieldValue.serverTimestamp())).await()
            val granted = if (HealthConnectClient.getSdkStatus(this@MainActivity) == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(this@MainActivity).permissionController.getGrantedPermissions() else emptySet()
            status.text = "Device: "+uid.takeLast(8)+"\nSteps: "+(metrics.first { it.endsWith("READ_STEPS") } in granted)+"\nSleep: "+(metrics.first { it.endsWith("READ_SLEEP") } in granted)+"\nBackground: "+(BG in granted)+"\nApprove this ID in your dashboard."
            schedule(false)
        } catch (e: Exception) { status.text = "Registration or permission check failed. Check internet and project setup." }
    }
    private fun schedule(now: Boolean) {
        val wm = WorkManager.getInstance(this)
        val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        wm.enqueueUniquePeriodicWork("fitmesh-periodic", ExistingPeriodicWorkPolicy.KEEP, PeriodicWorkRequestBuilder<SyncWorker>(30, TimeUnit.MINUTES).setConstraints(constraints).addTag("fitmesh").build())
        if (now) wm.enqueueUniqueWork("fitmesh-manual", ExistingWorkPolicy.KEEP, OneTimeWorkRequestBuilder<SyncWorker>().setConstraints(constraints).addTag("fitmesh").build())
    }
}

class PrivacyActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(TextView(this).apply { text = "FitMesh reads steps and sleep to share with your approved family operator. Stop sharing in FitMesh or revoke access in Health Connect. Contact your operator to delete cloud records."; setPadding(32,32,32,32) })
    }
}
