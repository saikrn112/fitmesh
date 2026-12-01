package org.fitmesh.app

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/**
 * Self-update without a store. Android never lets an app replace itself silently on first use, so:
 * 1. The background sync checks `version.json` at [BASE_URL] every few hours.
 * 2. A newer build is downloaded and its SHA-256 verified, then a notification says "Update ready".
 * 3. Tapping it installs through PackageInstaller. Android asks "Update this app?" (and, the first time,
 *    to allow "Install unknown apps" for FitMesh). On Android 12+ later updates can skip the prompt once
 *    FitMesh is its own installer of record.
 * Updates must be signed with the same key as the installed app, or Android refuses them.
 */
internal object Updater {
    /** Latest-release download base; `version.json` + `FitMesh.apk` live here. */
    const val BASE_URL = "https://github.com/saikrn112/fitmesh/releases/latest/download"
    private const val CHECK_EVERY_MS = 6 * 3600 * 1000L
    private const val CHANNEL = "updates"
    private const val NOTIFICATION_ID = 42
    const val EXTRA_INSTALL = "org.fitmesh.app.INSTALL_UPDATE"

    data class Release(val versionCode: Int, val versionName: String, val sha256: String)

    private fun updatesDir(ctx: Context) = File(ctx.filesDir, "updates").apply { mkdirs() }
    fun readyApk(ctx: Context): File? = if (!BuildConfig.SELF_UPDATE) null else updatesDir(ctx).listFiles()?.firstOrNull { it.name.endsWith(".apk") && it.name.contains(".verified.") }

    /** Background entry point (from the sync). Never throws. */
    suspend fun checkAndPrepare(ctx: Context, force: Boolean = false) {
        if (!BuildConfig.SELF_UPDATE) return // Play build: the store updates the app
        val prefs = consent(ctx)
        val now = System.currentTimeMillis()
        if (!force && now - prefs.getLong("lastUpdateCheck", 0) < CHECK_EVERY_MS) return
        prefs.edit().putLong("lastUpdateCheck", now).apply()
        try {
            val release = fetchRelease() ?: return
            if (release.versionCode <= BuildConfig.VERSION_CODE) {
                updatesDir(ctx).listFiles()?.forEach { it.delete() } // installed already: clean up
                return
            }
            val target = File(updatesDir(ctx), "FitMesh-${release.versionCode}.verified.apk")
            if (!target.exists()) {
                updatesDir(ctx).listFiles()?.forEach { it.delete() }
                val tmp = File(updatesDir(ctx), "download.tmp")
                download("$BASE_URL/FitMesh.apk", tmp)
                if (sha256(tmp) != release.sha256.lowercase()) { tmp.delete(); Log.w(TAG, "update rejected code=CHECKSUM_MISMATCH"); return }
                tmp.renameTo(target)
            }
            Log.i(TAG, "update ready from=${BuildConfig.VERSION_CODE} to=${release.versionCode}")
            notifyReady(ctx, release)
        } catch (e: Exception) {
            Log.w(TAG, "update check failed type=${e.javaClass.simpleName}")
        }
    }

    private suspend fun fetchRelease(): Release? = withContext(Dispatchers.IO) {
        val conn = (URL("$BASE_URL/version.json").openConnection() as HttpURLConnection).apply {
            connectTimeout = 15_000; readTimeout = 15_000; instanceFollowRedirects = true
        }
        try {
            if (conn.responseCode != 200) return@withContext null
            val j = JSONObject(conn.inputStream.bufferedReader().readText())
            Release(j.getInt("versionCode"), j.optString("versionName"), j.getString("sha256"))
        } finally { conn.disconnect() }
    }

    private suspend fun download(url: String, to: File) = withContext(Dispatchers.IO) {
        var u = URL(url)
        repeat(5) { // follow cross-host redirects (GitHub → its CDN)
            val c = (u.openConnection() as HttpURLConnection).apply {
                connectTimeout = 20_000; readTimeout = 60_000; instanceFollowRedirects = false
            }
            try {
                when (c.responseCode) {
                    in 300..399 -> { u = URL(u, c.getHeaderField("Location")); return@repeat }
                    200 -> { c.inputStream.use { input -> to.outputStream().use { input.copyTo(it) } }; return@withContext }
                    else -> error("HTTP ${c.responseCode}")
                }
            } finally { c.disconnect() }
        }
        error("too many redirects")
    }

    private fun sha256(f: File): String = f.inputStream().use { input ->
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(1 shl 16)
        while (true) { val n = input.read(buf); if (n < 0) break; md.update(buf, 0, n) }
        md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun notifyReady(ctx: Context, release: Release) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "App updates", NotificationManager.IMPORTANCE_HIGH))
        val open = PendingIntent.getActivity(ctx, 1,
            Intent(ctx, MainActivity::class.java).putExtra(EXTRA_INSTALL, true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = android.app.Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("FitMesh update ready")
            .setContentText("Tap to install. It only takes a moment.")
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try { nm.notify(NOTIFICATION_ID, n) } catch (e: SecurityException) { Log.w(TAG, "update notification blocked") }
    }

    /** Foreground: install the verified APK, sending the user to "Install unknown apps" first if needed. */
    fun install(activity: Activity) {
        val apk = readyApk(activity) ?: return
        val pm = activity.packageManager
        if (!pm.canRequestPackageInstalls()) {
            Log.i(TAG, "update needs install-unknown-apps permission")
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}")))
            return
        }
        val installer = pm.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(activity.packageName)
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("FitMesh.apk", 0, apk.length()).use { out -> apk.inputStream().use { it.copyTo(out) }; session.fsync(out) }
            val result = PendingIntent.getBroadcast(activity, 2, Intent(activity, InstallResultReceiver::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            session.commit(result.intentSender)
        }
        Log.i(TAG, "update install started")
    }
}

/** Receives PackageInstaller results; shows Android's confirmation when user action is required. */
class InstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_SUCCESS -> Log.i(TAG, "update installed")
            else -> Log.w(TAG, "update install failed status=$status")
        }
    }
}
