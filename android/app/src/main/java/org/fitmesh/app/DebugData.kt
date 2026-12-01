package org.fitmesh.app

import android.content.Context
import android.util.Log
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.metadata.Metadata
import java.time.LocalDate
import java.time.ZoneId

/**
 * DEBUG BUILDS ONLY. Writes / deletes obviously synthetic steps and sleep records in Health Connect
 * so the sync can be tested on a developer phone without real wearable data.
 * The WRITE_* permissions are declared only in src/debug/AndroidManifest.xml, so release builds
 * cannot write even if this code were reached. Records use fixed clientRecordIds
 * ("fitmesh-synthetic-…"): re-seeding upserts, and delete only removes these records
 * (Health Connect never lets an app delete another app's data).
 */
internal object DebugData {
    val writePermissions = setOf(
        HealthPermission.getWritePermission(StepsRecord::class),
        HealthPermission.getWritePermission(SleepSessionRecord::class),
    )
    private const val DAYS = 7L
    private const val VERSION = 2L

    private fun stepsId(date: LocalDate) = "fitmesh-synthetic-steps-$date"
    private fun sleepId(date: LocalDate) = "fitmesh-synthetic-sleep-$date"

    /** Returns null on success, otherwise a short error code. */
    /** [skipDays] > 0 leaves the most recent days empty (simulates a watch that stopped syncing). */
    suspend fun seed(ctx: Context, skipDays: Long = 0): String? = guarded("seed") {
        val client = HealthConnectClient.getOrCreate(ctx)
        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        val records = buildList {
            for (offset in skipDays until DAYS) {
                val date = today.minusDays(offset)
                // Steps: one 1-hour block 10:00–11:00 (today only if already past 11:00).
                val sStart = date.atTime(10, 0).atZone(zone)
                val sEnd = date.atTime(11, 0).atZone(zone)
                if (sEnd.toInstant().isBefore(java.time.Instant.now())) {
                    add(StepsRecord(sStart.toInstant(), sStart.offset, sEnd.toInstant(), sEnd.offset,
                        count = 1000L + 111L * offset, // obviously fake: 1000, 1111, 1222, …
                        metadata = Metadata.manualEntry(stepsId(date), VERSION)))
                }
                // Sleep: the night ending on `date`, 23:00 (day before) → 07:00, with stages.
                val zStart = date.minusDays(1).atTime(23, 0).atZone(zone)
                val zEnd = date.atTime(7, 0).atZone(zone)
                if (zEnd.toInstant().isBefore(java.time.Instant.now())) {
                    val t = zStart.toInstant()
                    fun at(h: Long) = t.plusSeconds(h * 3600)
                    // Light/deep (non-REM), REM cycles plus a short awake spell.
                    val stages = listOf(
                        SleepSessionRecord.Stage(at(0), at(1), SleepSessionRecord.STAGE_TYPE_LIGHT),
                        SleepSessionRecord.Stage(at(1), at(3), SleepSessionRecord.STAGE_TYPE_DEEP),
                        SleepSessionRecord.Stage(at(3), at(4), SleepSessionRecord.STAGE_TYPE_REM),
                        SleepSessionRecord.Stage(at(4), at(5), SleepSessionRecord.STAGE_TYPE_AWAKE),
                        SleepSessionRecord.Stage(at(5), at(7), SleepSessionRecord.STAGE_TYPE_LIGHT),
                        SleepSessionRecord.Stage(at(7), at(8), SleepSessionRecord.STAGE_TYPE_REM),
                    )
                    add(SleepSessionRecord(zStart.toInstant(), zStart.offset, zEnd.toInstant(), zEnd.offset,
                        metadata = Metadata.manualEntry(sleepId(date), VERSION),
                        title = "FitMesh synthetic", notes = null, stages = stages))
                }
            }
        }
        client.insertRecords(records)
        Log.i(TAG, "debug synthetic seed ok records=${records.size}")
    }

    suspend fun clear(ctx: Context): String? = guarded("clear") {
        val client = HealthConnectClient.getOrCreate(ctx)
        val today = LocalDate.now(ZoneId.systemDefault())
        // Cover a wider window than seed in case it was seeded on earlier days.
        val dates = (0L until 30L).map { today.minusDays(it) }
        client.deleteRecords(StepsRecord::class, emptyList(), dates.map(::stepsId))
        client.deleteRecords(SleepSessionRecord::class, emptyList(), dates.map(::sleepId))
        Log.i(TAG, "debug synthetic clear ok")
    }

    private suspend fun guarded(op: String, block: suspend () -> Unit): String? {
        if (!BuildConfig.DEV_TOOLS) return "DEV_TOOLS_OFF"
        return try { block(); null }
        catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: SecurityException) { Log.w(TAG, "debug synthetic $op error code=WRITE_PERMISSION_MISSING"); "WRITE_PERMISSION_MISSING" }
        catch (e: Exception) { Log.w(TAG, "debug synthetic $op error type=${e.javaClass.simpleName}"); "WRITE_FAILED" }
    }
}
