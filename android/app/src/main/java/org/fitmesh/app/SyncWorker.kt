package org.fitmesh.app

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters

/** Periodic background sync. Requires READ_HEALTH_DATA_IN_BACKGROUND (enforced in [Sync.run]). */
class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val code = Sync.run(applicationContext, manual = false)
        // Checklist: pick up plan changes from the organizer and resend any unsent ticks.
        Checklist.pull(applicationContext)
        Checklist.upload(applicationContext)
        Updater.checkAndPrepare(applicationContext)
        return when {
            code == null || code !in RETRYABLE -> Result.success()
            runAttemptCount < 5 -> Result.retry()
            else -> Result.failure()
        }
    }
}
