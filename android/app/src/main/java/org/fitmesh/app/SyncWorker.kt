package org.fitmesh.app

import android.content.Context
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.Source
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.CancellationException
import java.time.LocalDate
import java.time.ZoneId
import java.security.MessageDigest

class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val prefs = consent(applicationContext)
        if (!prefs.getBoolean("allowed", false)) return Result.success()
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return Result.success()
        val db = FirebaseFirestore.getInstance()
        val device = db.collection("devices").document(uid)
        try {
            val approval = device.get(Source.SERVER).await()
            if (!approval.exists() || approval.getBoolean("enabled") != true) return Result.success()
            val allowed = approval.get("metrics") as? List<*> ?: emptyList<Any>()
            val status = device.collection("status").document("current")
            val client = if (HealthConnectClient.getSdkStatus(applicationContext) == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(applicationContext) else null
            val granted = client?.permissionController?.getGrantedPermissions() ?: emptySet()
            val report = mutableMapOf<String,Any>("heartbeat" to FieldValue.serverTimestamp(), "version" to "0.1.0", "stepsPermission" to granted.any { it.endsWith("READ_STEPS") }, "sleepPermission" to granted.any { it.endsWith("READ_SLEEP") }, "backgroundPermission" to (BG in granted))
            status.set(report, com.google.firebase.firestore.SetOptions.merge()).await()
            if (client == null || BG !in granted) return Result.success()
            val zone = ZoneId.systemDefault()
            val today = LocalDate.now(zone)
            for (offset in 0L..6L) {
                if (!prefs.getBoolean("allowed", false)) return Result.success()
                val date = today.minusDays(offset)
                val start = date.atStartOfDay(zone).toInstant()
                val end = date.plusDays(1).atStartOfDay(zone).toInstant()
                val range = TimeRangeFilter.between(start,end)
                if ("steps" in allowed && granted.any { it.endsWith("READ_STEPS") }) {
                    val result = client.aggregate(AggregateRequest(metrics=setOf(StepsRecord.COUNT_TOTAL), timeRangeFilter=range))
                    val count = result[StepsRecord.COUNT_TOTAL]
                    if (count != null && prefs.getBoolean("allowed", false)) {
                        device.collection("steps").document(date.toString()).set(mapOf("date" to date.toString(), "zone" to zone.id, "count" to count, "fetchedAt" to FieldValue.serverTimestamp())).await()
                    }
                }
                if ("sleep" in allowed && granted.any { it.endsWith("READ_SLEEP") }) {
                    var page: String? = null
                    do {
                        val response = client.readRecords(ReadRecordsRequest(SleepSessionRecord::class, timeRangeFilter=range, pageToken=page))
                        for (record in response.records) {
                            if (!prefs.getBoolean("allowed", false)) return Result.success()
                            val key = MessageDigest.getInstance("SHA-256").digest((record.metadata.dataOrigin.packageName+":"+record.metadata.id).toByteArray()).joinToString("") { "%02x".format(it) }
                            device.collection("sleep").document(key).set(mapOf("start" to record.startTime.toString(), "end" to record.endTime.toString(), "source" to record.metadata.dataOrigin.packageName, "stages" to record.stages.map { mapOf("start" to it.startTime.toString(), "end" to it.endTime.toString(), "type" to it.stage) }, "fetchedAt" to FieldValue.serverTimestamp())).await()
                        }
                        page = response.pageToken
                    } while (page != null)
                }
            }
            status.set(mapOf("lastCompletedScan" to FieldValue.serverTimestamp()), com.google.firebase.firestore.SetOptions.merge()).await()
            return Result.success()
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { return if (runAttemptCount < 5) Result.retry() else Result.failure() }
    }
}
