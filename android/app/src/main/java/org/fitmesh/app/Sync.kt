package org.fitmesh.app

import android.content.Context
import android.util.Log
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.DocumentReference
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.FirebaseFirestoreException
import com.google.firebase.firestore.FirebaseFirestoreSettings
import com.google.firebase.firestore.MemoryCacheSettings
import com.google.firebase.firestore.SetOptions
import com.google.firebase.firestore.Source
import com.google.firebase.Timestamp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeout
import androidx.health.connect.client.request.AggregateGroupByPeriodRequest
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import java.security.MessageDigest
import java.time.LocalDate
import java.time.Period
import java.time.ZoneId

internal const val TAG = "FitMesh"
internal val STEPS = metrics.first { it.endsWith("READ_STEPS") }
internal val SLEEP = metrics.first { it.endsWith("READ_SLEEP") }

/**
 * Memory-only Firestore cache: no on-disk offline persistence. If an upload fails we rely on
 * the next run's 7-day rescan (deterministic document IDs) instead of a local queue.
 */
internal val firestore: FirebaseFirestore by lazy {
    FirebaseFirestore.getInstance().apply {
        firestoreSettings = FirebaseFirestoreSettings.Builder()
            .setLocalCacheSettings(MemoryCacheSettings.newBuilder().build())
            .build()
    }
}

internal fun sdkStatusName(code: Int) = when (code) {
    HealthConnectClient.SDK_AVAILABLE -> "AVAILABLE"
    HealthConnectClient.SDK_UNAVAILABLE -> "UNAVAILABLE"
    HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> "UPDATE_REQUIRED"
    else -> "UNKNOWN_$code"
}

/** Readable Health Connect sleep stage; raw int is kept alongside. light/deep = non-REM. */
internal fun stageName(type: Int) = when (type) {
    SleepSessionRecord.STAGE_TYPE_AWAKE -> "awake"
    SleepSessionRecord.STAGE_TYPE_SLEEPING -> "sleeping"
    SleepSessionRecord.STAGE_TYPE_OUT_OF_BED -> "out_of_bed"
    SleepSessionRecord.STAGE_TYPE_LIGHT -> "light"
    SleepSessionRecord.STAGE_TYPE_DEEP -> "deep"
    SleepSessionRecord.STAGE_TYPE_REM -> "rem"
    SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED -> "awake_in_bed"
    else -> "unknown"
}

/** Short, safe error codes. Never contain health values, stack traces or personal data. */
internal class SyncError(val code: String, val detail: String? = null) : Exception(code)

/** Codes worth a WorkManager retry; everything else waits for the next periodic run. */
internal val RETRYABLE = setOf("NETWORK_TIMEOUT", "NETWORK_UNAVAILABLE", "UPLOAD_FAILED")

internal object Sync {
    private const val RUN_TIMEOUT_MS = 300_000L
    /** History backfill: walk back this far, one chunk at a time, after the recent rescan. */
    private const val BACKFILL_DAYS = 730L
    private const val BACKFILL_CHUNK_DAYS = 120L
    private const val BACKFILL_BUDGET_MANUAL_MS = 150_000L
    private const val BACKFILL_BUDGET_PERIODIC_MS = 60_000L
    private const val STATUS_TIMEOUT_MS = 15_000L
    private const val DAYS = 7L

    /** Runs one sync. Returns null on success (or a quiet skip), otherwise a safe error code. */
    suspend fun run(ctx: Context, manual: Boolean): String? {
        val trigger = if (manual) "manual" else "periodic"
        val prefs = consent(ctx)
        if (!prefs.getBoolean("allowed", false)) { Log.i(TAG, "sync skipped trigger=$trigger reason=NO_CONSENT"); return null }
        val uid = FirebaseAuth.getInstance().currentUser?.uid
        if (uid == null) { Log.w(TAG, "sync error trigger=$trigger code=AUTH_MISSING"); return "AUTH_MISSING" }
        val device = firestore.collection("devices").document(uid)
        val status = device.collection("status").document("current")
        Log.i(TAG, "sync start trigger=$trigger")
        RunJournal.begin(ctx, trigger)
        try { return runJournaled(ctx, prefs, device, status, manual, trigger) } finally { RunJournal.end(ctx) }
    }

    private suspend fun runJournaled(ctx: Context, prefs: android.content.SharedPreferences, device: DocumentReference,
                                     status: DocumentReference, manual: Boolean, trigger: String): String? {
        var uploaded = false
        var detail: String? = null
        val code = try {
            withTimeout(RUN_TIMEOUT_MS) { syncOnce(ctx, device, status, manual, trigger) }.also { uploaded = true }
        } catch (e: TimeoutCancellationException) { "NETWORK_TIMEOUT" }
        catch (e: CancellationException) { throw e }
        catch (e: SyncError) { detail = e.detail; e.code }
        catch (e: FirebaseFirestoreException) {
            when (e.code) {
                FirebaseFirestoreException.Code.PERMISSION_DENIED -> "FIRESTORE_DENIED"
                FirebaseFirestoreException.Code.UNAVAILABLE -> "NETWORK_UNAVAILABLE"
                FirebaseFirestoreException.Code.RESOURCE_EXHAUSTED -> "QUOTA_EXCEEDED"
                else -> "UPLOAD_FAILED"
            }
        } catch (e: Exception) { Log.w(TAG, "unexpected exception type=${e.javaClass.simpleName}"); "UNEXPECTED" }
        if (uploaded) prefs.edit().putLong("lastSuccessMillis", System.currentTimeMillis()).apply()
        if (code == null) {
            prefs.edit().remove("lastError").apply()
        } else {
            Log.w(TAG, "sync error trigger=$trigger code=$code")
            prefs.edit().putString("lastError", code).apply()
            if (!uploaded) recordError(status, code, trigger, detail) // a partial upload already recorded its warning
        }
        return code
    }

    private suspend fun recordError(status: DocumentReference, code: String, trigger: String, detail: String? = null) {
        try {
            withTimeout(STATUS_TIMEOUT_MS) {
                status.set(mapOf(
                    "heartbeat" to FieldValue.serverTimestamp(),
                    "lastError" to code,
                    "lastErrorAt" to FieldValue.serverTimestamp(),
                    "lastErrorDetail" to (detail ?: FieldValue.delete()),
                    "lastRunResult" to code,
                    "trigger" to trigger,
                ), SetOptions.merge()).await()
            }
        } catch (e: CancellationException) {
            if (e !is TimeoutCancellationException) throw e
            Log.w(TAG, "status error write failed code=$code reason=TIMEOUT")
        } catch (e: Exception) {
            Log.w(TAG, "status error write failed code=$code reason=${(e as? FirebaseFirestoreException)?.code ?: e.javaClass.simpleName}")
        }
    }

    /** Wraps Health Connect calls so failures surface as safe codes. */
    private suspend fun <T> hc(block: suspend () -> T): T = try { block() }
        catch (e: CancellationException) { throw e }
        catch (e: SecurityException) { throw SyncError("PERMISSION_MISSING") }
        catch (e: Exception) {
            // Exception class only (plus a rate-limit marker): enough to diagnose remotely, never data.
            val limited = (e.message ?: "").let { it.contains("quota", true) || it.contains("rate limit", true) }
            val detail = e.javaClass.simpleName.take(48) + if (limited) ":rate" else ""
            Log.w(TAG, "HC read failed type=$detail")
            throw SyncError(if (limited) "HC_RATE_LIMITED" else "READ_FAILED", detail)
        }

    /** Returns null on full success, or a warning code if only some allowed metrics could be read. */
    private suspend fun syncOnce(ctx: Context, device: DocumentReference, status: DocumentReference, manual: Boolean, trigger: String): String? {
        val prefs = consent(ctx)
        val sdk = HealthConnectClient.getSdkStatus(ctx)
        val client = if (sdk == HealthConnectClient.SDK_AVAILABLE) HealthConnectClient.getOrCreate(ctx) else null
        val granted = if (client != null) hc { client.permissionController.getGrantedPermissions() } else emptySet()

        // Phone settings that break unattended sync (reported so the organizer sees them remotely).
        val hibernationExempt = withContext(Dispatchers.IO) { PhoneHealth.hibernationExempt(ctx) }
        val battery = PhoneHealth.batteryUnrestricted(ctx)
        val notifications = PhoneHealth.notificationsAllowed(ctx)
        PhoneHealth.maybeNotify(ctx, buildList {
            if (!battery) add(PhoneHealth.Issue.BATTERY)
            if (hibernationExempt == false) add(PhoneHealth.Issue.HIBERNATION)
        })

        // Heartbeat first, so the organizer can see the phone is alive even before approval.
        status.set(mapOf(
            "heartbeat" to FieldValue.serverTimestamp(),
            "version" to BuildConfig.VERSION_NAME,
            "trigger" to trigger,
            "hcStatus" to sdkStatusName(sdk),
            "stepsPermission" to (STEPS in granted),
            "sleepPermission" to (SLEEP in granted),
            "backgroundPermission" to (BG in granted),
            "historyPermission" to (HISTORY in granted),
            "batteryUnrestricted" to battery,
            "notificationsAllowed" to notifications,
            // Run journal + background category: explains gaps ("killed mid-sync", "rarely run").
            "lastRunAt" to FieldValue.serverTimestamp(),
            "interruptedCount" to RunJournal.interruptedCount(ctx),
            "standbyBucket" to RunJournal.standbyBucket(ctx),
        ) + (if (hibernationExempt != null) mapOf("hibernationExempt" to hibernationExempt) else emptyMap())
          + (consent(ctx).getLong("lastInterruptedMillis", 0L).takeIf { it > 0 }
                ?.let { mapOf("lastInterruptedAt" to Timestamp(java.util.Date(it))) } ?: emptyMap()),
            SetOptions.merge()).await()

        val approval = device.get(Source.SERVER).await()
        if (!approval.exists() || approval.getBoolean("enabled") != true) throw SyncError("NOT_APPROVED")
        val allowed = (approval.get("metrics") as? List<*>)?.filterIsInstance<String>()?.toSet() ?: emptySet()
        if (client == null) throw SyncError("HC_UNAVAILABLE")
        // Health Connect only allows background reads with this permission; a manual sync runs in the foreground.
        if (!manual && BG !in granted) throw SyncError("BG_PERMISSION_MISSING")
        val doSteps = "steps" in allowed && STEPS in granted
        val doSleep = "sleep" in allowed && SLEEP in granted
        val doHeart = "heart" in allowed && HEART in granted // optional: never makes the sync fail
        val missing = ("steps" in allowed && !doSteps) || ("sleep" in allowed && !doSleep)
        if (!doSteps && !doSleep) throw SyncError("PERMISSION_MISSING")

        // Read everything first so read failures and upload failures stay distinct.
        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        val steps = mutableListOf<Pair<LocalDate, Long>>()
        // Freshness: when the newest record is from (watch not syncing = old even if uploads succeed).
        val stepsNewest = if (doSteps) hc {
            client.readRecords(ReadRecordsRequest(StepsRecord::class,
                timeRangeFilter = TimeRangeFilter.after(today.minusDays(DAYS).atStartOfDay(zone).toInstant()),
                ascendingOrder = false, pageSize = 1)).records.firstOrNull()?.endTime
        } else null
        // Which device wrote recent steps: the watch going quiet while the phone still counts steps
        // means it's not worn (or dead); the phone's own step counter would otherwise hide that.
        val recentSteps = if (doSteps) hc {
            client.readRecords(ReadRecordsRequest(StepsRecord::class,
                timeRangeFilter = TimeRangeFilter.after(java.time.Instant.now().minus(java.time.Duration.ofHours(36))),
                ascendingOrder = false, pageSize = 1000)).records
        } else emptyList()
        fun kind(r: StepsRecord) = when (r.metadata.device?.type) {
            androidx.health.connect.client.records.metadata.Device.TYPE_WATCH,
            androidx.health.connect.client.records.metadata.Device.TYPE_RING,
            androidx.health.connect.client.records.metadata.Device.TYPE_FITNESS_BAND -> "watch"
            androidx.health.connect.client.records.metadata.Device.TYPE_PHONE -> "phone"
            null -> "none"
            else -> "other"
        }
        val stepDevices = recentSteps.map(::kind).toSortedSet().joinToString(",")
        val watchSeen = recentSteps.firstOrNull { kind(it) == "watch" }?.endTime
        if (watchSeen != null) consent(ctx).edit().putLong("lastWatchMillis", watchSeen.toEpochMilli()).apply()
        val lastWatch = consent(ctx).getLong("lastWatchMillis", 0L).takeIf { it > 0 }?.let { java.time.Instant.ofEpochMilli(it) }
        val phoneNewest = recentSteps.firstOrNull { kind(it) == "phone" }?.endTime
        Watchdog.checkWatch(ctx, if (lastWatch != null) lastWatch else if (stepDevices == "none") stepsNewest else null,
            phoneNewest, tagged = lastWatch != null)
        Log.i(TAG, "step devices=$stepDevices") // device kinds only, no values
        if (doSteps) for (offset in 0 until DAYS) {
            val date = today.minusDays(offset)
            val range = TimeRangeFilter.between(date.atStartOfDay(zone).toInstant(), date.plusDays(1).atStartOfDay(zone).toInstant())
            val count = hc { client.aggregate(AggregateRequest(metrics = setOf(StepsRecord.COUNT_TOTAL), timeRangeFilter = range)) }[StepsRecord.COUNT_TOTAL]
            if (count != null) steps += date to count // missing is not zero: no record, no doc
        }
        val sleep = mutableListOf<SleepSessionRecord>()
        if (doSleep) {
            // One window for the whole period so sessions crossing midnight are read once. Starts a day
            // early so a night that began the evening before the oldest day is included.
            val range = TimeRangeFilter.between(today.minusDays(DAYS).atStartOfDay(zone).toInstant(), today.plusDays(1).atStartOfDay(zone).toInstant())
            var page: String? = null
            do {
                val response = hc { client.readRecords(ReadRecordsRequest(SleepSessionRecord::class, timeRangeFilter = range, pageToken = page)) }
                sleep += response.records
                page = response.pageToken
            } while (page != null)
        }

        // Heart rate: 5-minute averages per local day for the last 3 days (0 = no reading).
        val heartDays = if (doHeart) try { heartBins(client, zone, today) } catch (e: SyncError) { Log.w(TAG, "heart read failed code=${e.code}"); emptyMap() } else emptyMap()

        var skipped = 0
        pendingHashes.clear() // drop markers from a previous attempt that failed mid-way
        for ((date, count) in steps) {
            if (!prefs.getBoolean("allowed", false)) { Log.i(TAG, "sync stopped: consent withdrawn"); return null }
            val content = mapOf("date" to date.toString(), "zone" to zone.id, "count" to count)
            if (unchanged(ctx, "steps/$date", content)) { skipped++; continue }
            device.collection("steps").document(date.toString()).set(content + ("fetchedAt" to FieldValue.serverTimestamp())).await()
        }
        for (record in sleep) {
            if (!prefs.getBoolean("allowed", false)) { Log.i(TAG, "sync stopped: consent withdrawn"); return null }
            if (unchanged(ctx, "sleep/${sleepKey(record)}", sleepContent(record))) { skipped++; continue }
            writeSleep(device, record).await()
        }
        for ((date, bins) in heartDays) {
            if (!prefs.getBoolean("allowed", false)) return null
            val content = mapOf("date" to date.toString(), "zone" to zone.id,
                "start" to date.atStartOfDay(zone).toInstant().toString(), "step" to HEART_STEP_MIN, "bpm" to bins)
            if (unchanged(ctx, "heart/$date", content)) { skipped++; continue }
            device.collection("heart").document(date.toString()).set(content + ("fetchedAt" to FieldValue.serverTimestamp())).await()
        }
        commitHashes(ctx)

        val done = mutableMapOf<String, Any>(
            "lastSuccessfulUpload" to FieldValue.serverTimestamp(),
            "lastRunResult" to (if (missing) "PERMISSION_MISSING" else "OK"),
            "stepsDocs" to steps.size,
            "sleepDocs" to sleep.size,
        )
        stepsNewest?.let { done["stepsNewestAt"] = Timestamp(java.util.Date.from(it)) }
        lastWatch?.let { done["watchNewestAt"] = Timestamp(java.util.Date.from(it)) }
        if (doSteps) done["stepDevices"] = stepDevices.take(32)
        sleep.maxOfOrNull { it.endTime }?.let { done["sleepNewestAt"] = Timestamp(java.util.Date.from(it)) }
        if (missing) {
            done["lastError"] = "PERMISSION_MISSING"; done["lastErrorAt"] = FieldValue.serverTimestamp()
        } else {
            done["lastError"] = FieldValue.delete(); done["lastErrorAt"] = FieldValue.delete(); done["lastErrorDetail"] = FieldValue.delete()
        }
        status.set(done, SetOptions.merge()).await()
        // Counts only; never log health values.
        Log.i(TAG, "sync ok trigger=$trigger stepsDocs=${steps.size} sleepDocs=${sleep.size} unchangedSkipped=$skipped partial=$missing")

        // History backfill, after the recent data is safely up. Never fails the sync: an interrupted
        // chunk is simply retried next run (the checkpoint only advances after its writes land).
        val budget = if (manual) BACKFILL_BUDGET_MANUAL_MS else BACKFILL_BUDGET_PERIODIC_MS
        val started = System.currentTimeMillis()
        try {
            while (System.currentTimeMillis() - started < budget && prefs.getBoolean("allowed", false)) {
                if (!backfillChunk(ctx, client, device, zone, today, doSteps, doSleep, history = HISTORY in granted)) break
            }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { Log.w(TAG, "backfill paused type=${e.javaClass.simpleName}") }
        return if (missing) "PERMISSION_MISSING" else null
    }

    /** Skips uploads whose content hasn't changed since the last successful write (saves quota). */
    private fun unchanged(ctx: Context, path: String, content: Map<String, Any?>): Boolean {
        val hash = MessageDigest.getInstance("SHA-256").digest(content.toString().toByteArray())
            .joinToString("") { "%02x".format(it) }.take(24)
        val store = ctx.getSharedPreferences("fitmesh-uploads", 0)
        if (store.getString(path, null) == hash) return true
        pendingHashes[path] = hash
        return false
    }
    private val pendingHashes = mutableMapOf<String, String>()
    private fun commitHashes(ctx: Context) {
        if (pendingHashes.isEmpty()) return
        ctx.getSharedPreferences("fitmesh-uploads", 0).edit().apply { pendingHashes.forEach { (k, v) -> putString(k, v) } }.apply()
        pendingHashes.clear()
    }

    private fun sleepContent(record: SleepSessionRecord): Map<String, Any?> = mapOf(
        "start" to record.startTime.toString(),
        "end" to record.endTime.toString(),
        "source" to record.metadata.dataOrigin.packageName,
        "stages" to record.stages.map { mapOf("start" to it.startTime.toString(), "end" to it.endTime.toString(), "type" to it.stage, "stage" to stageName(it.stage)) },
        // When the source last (re)wrote this session; lets the dashboard prefer a re-analysed version
        // over an older overlapping one (Samsung Health keeps both).
        "modifiedAt" to record.metadata.lastModifiedTime.toString(),
    )

    private const val HEART_STEP_MIN = 5L

    /** Per local day: 288 five-minute average bpm values (0 where there was no reading). */
    private suspend fun heartBins(client: HealthConnectClient, zone: ZoneId, today: LocalDate): Map<LocalDate, List<Long>> {
        val from = today.minusDays(2)
        val sums = mutableMapOf<LocalDate, LongArray>()
        val counts = mutableMapOf<LocalDate, IntArray>()
        val range = TimeRangeFilter.between(from.atStartOfDay(zone).toInstant(), today.plusDays(1).atStartOfDay(zone).toInstant())
        var page: String? = null
        do {
            val response = hc { client.readRecords(ReadRecordsRequest(androidx.health.connect.client.records.HeartRateRecord::class,
                timeRangeFilter = range, pageToken = page, pageSize = 1000)) }
            for (r in response.records) for (s in r.samples) {
                val local = s.time.atZone(zone)
                val day = local.toLocalDate()
                val bin = (local.hour * 60 + local.minute) / HEART_STEP_MIN.toInt()
                sums.getOrPut(day) { LongArray(288) }[bin] += s.beatsPerMinute
                counts.getOrPut(day) { IntArray(288) }[bin] += 1
            }
            page = response.pageToken
        } while (page != null)
        return sums.mapValues { (day, s) -> val c = counts[day]!!; List(288) { i -> if (c[i] == 0) 0L else s[i] / c[i] } }
    }

    private fun sleepKey(record: SleepSessionRecord) = MessageDigest.getInstance("SHA-256")
        .digest((record.metadata.dataOrigin.packageName + ":" + record.metadata.id).toByteArray())
        .joinToString("") { "%02x".format(it) }

    private fun writeSleep(device: DocumentReference, record: SleepSessionRecord): Task<Void> {
        return device.collection("sleep").document(sleepKey(record))
            .set(sleepContent(record) + ("fetchedAt" to FieldValue.serverTimestamp()))
    }

    /**
     * Uploads the next older chunk of history (up to [BACKFILL_CHUNK_DAYS], back to [BACKFILL_DAYS],
     * or 30 days without READ_HEALTH_DATA_HISTORY). Returns false when there is nothing left.
     * Checkpoint "backfillOldest" (local only) is the oldest day already covered.
     */
    private suspend fun backfillChunk(
        ctx: Context, client: HealthConnectClient, device: DocumentReference, zone: ZoneId, today: LocalDate,
        doSteps: Boolean, doSleep: Boolean, history: Boolean,
    ): Boolean {
        val prefs = consent(ctx)
        val limit = today.minusDays(if (history) BACKFILL_DAYS else 29)
        val oldestDone = prefs.getString("backfillOldest", null)?.let(LocalDate::parse) ?: today.minusDays(DAYS)
        if (!oldestDone.isAfter(limit)) return false
        val chunkEnd = oldestDone // exclusive
        val chunkStart = maxOf(limit, oldestDone.minusDays(BACKFILL_CHUNK_DAYS))
        val writes = mutableListOf<Task<Void>>()
        var stepsN = 0
        var sleepN = 0
        if (doSteps) {
            val groups = hc {
                client.aggregateGroupByPeriod(AggregateGroupByPeriodRequest(
                    metrics = setOf(StepsRecord.COUNT_TOTAL),
                    timeRangeFilter = TimeRangeFilter.between(chunkStart.atStartOfDay(), chunkEnd.atStartOfDay()),
                    timeRangeSlicer = Period.ofDays(1)))
            }
            for (g in groups) {
                val count = g.result[StepsRecord.COUNT_TOTAL] ?: continue // missing is not zero
                val date = g.startTime.toLocalDate()
                writes += device.collection("steps").document(date.toString()).set(mapOf(
                    "date" to date.toString(), "zone" to zone.id, "count" to count, "fetchedAt" to FieldValue.serverTimestamp()))
                stepsN++
            }
        }
        if (doSleep) {
            val range = TimeRangeFilter.between(chunkStart.atStartOfDay(zone).toInstant(), chunkEnd.atStartOfDay(zone).toInstant())
            var page: String? = null
            do {
                val response = hc { client.readRecords(ReadRecordsRequest(SleepSessionRecord::class, timeRangeFilter = range, pageToken = page)) }
                response.records.forEach { writes += writeSleep(device, it); sleepN++ }
                page = response.pageToken
            } while (page != null)
        }
        if (!prefs.getBoolean("allowed", false)) return false
        Tasks.whenAll(writes).await()
        prefs.edit().putString("backfillOldest", chunkStart.toString()).apply()
        // Chunk boundaries and counts only; never values.
        Log.i(TAG, "backfill chunk from=$chunkStart to=$chunkEnd stepsDocs=$stepsN sleepDocs=$sleepN")
        return chunkStart.isAfter(limit)
    }
}
