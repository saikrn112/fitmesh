package org.fitmesh.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.IntentCompat

/**
 * Phone settings that silently break an app nobody opens:
 *  - battery optimization (the OS defers or kills background sync),
 *  - "Pause app activity if unused" (Android revokes permissions and stops work after months),
 *  - notifications (needed to ask for help when something breaks).
 * Reported in status so the organizer sees problems remotely, shown as one-tap fixes in the app,
 * and, at most once a day, raised as a "Keep FitMesh working" notification.
 */
internal object PhoneHealth {
    enum class Issue(val title: String) {
        BATTERY("Battery: set FitMesh to Unrestricted"),
        HIBERNATION("Turn off “Pause app activity if unused”"),
        NOTIFICATIONS("Allow FitMesh notifications"),
    }

    fun batteryUnrestricted(ctx: Context): Boolean =
        ctx.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(ctx.packageName)

    /**
     * True if FitMesh is exempt from "Pause app activity if unused" (auto-revoke/hibernation), or the
     * feature doesn't exist (Android < 11); false if the OS may pause it; null if unknown.
     */
    fun hibernationExempt(ctx: Context): Boolean? = try {
        if (android.os.Build.VERSION.SDK_INT >= 30) ctx.packageManager.isAutoRevokeWhitelisted else true
    } catch (e: Exception) { null }

    fun notificationsAllowed(ctx: Context): Boolean = NotificationManagerCompat.from(ctx).areNotificationsEnabled()

    /** Blocking (hibernation check); call off the main thread. */
    fun issues(ctx: Context): List<Issue> = buildList {
        if (!batteryUnrestricted(ctx)) add(Issue.BATTERY)
        if (hibernationExempt(ctx) == false) add(Issue.HIBERNATION)
        if (!notificationsAllowed(ctx)) add(Issue.NOTIFICATIONS)
    }

    /** Settings screen that fixes [issue]. */
    fun fixIntent(ctx: Context, issue: Issue): Intent = when (issue) {
        // App details → Battery → Unrestricted. (The direct "ignore optimizations" prompt needs a
        // Play-restricted permission, so we open the app's settings instead.)
        Issue.BATTERY -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}"))
        Issue.HIBERNATION -> IntentCompat.createManageUnusedAppRestrictionsIntent(ctx, ctx.packageName)
        Issue.NOTIFICATIONS -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
    }.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    private const val CHANNEL = "keep-working"
    private const val NOTIFY_EVERY_MS = 24 * 3600 * 1000L

    /** At most daily: "Keep FitMesh working" → opens the app's fix card. */
    fun maybeNotify(ctx: Context, issues: List<Issue>) {
        val actionable = issues - Issue.NOTIFICATIONS // can't notify about notifications being off
        if (actionable.isEmpty()) return
        val prefs = consent(ctx)
        val now = System.currentTimeMillis()
        if (now - prefs.getLong("lastFixNotice", 0) < NOTIFY_EVERY_MS) return
        prefs.edit().putLong("lastFixNotice", now).apply()
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Keep FitMesh working", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(ctx, 3, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = android.app.Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("Keep FitMesh working")
            .setContentText("One setting needs a quick tap so your family stays updated.")
            .setContentIntent(open).setAutoCancel(true).build()
        try { nm.notify(7, n); Log.i(TAG, "fix notice shown issues=${actionable.joinToString(",")}") } catch (e: SecurityException) { }
    }
}
