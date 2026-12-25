package org.omarchypad.shell.wing

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Lightweight Foreground Service keeping the OPad Wing TCP/UDP heartbeat socket alive
 * when switching away to another app or dimming the screen on Android 14/15/16.
 *
 * Uses dynamic `context.packageName` for intent actions so side-by-side `org.omarchypad.shell`
 * and `org.omarchypad.shell.wing` builds never collide, and degrades gracefully if
 * POST_NOTIFICATIONS is not granted.
 */
class WingKeepaliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        if (action == disconnectAction(packageName)) {
            val cb = onDisconnectCallback
            onDisconnectCallback = null
            stopForegroundCompat()
            stopSelf()
            cb?.invoke()
            return START_NOT_STICKY
        }

        val peerName = intent?.getStringExtra(EXTRA_PEER_NAME)?.takeIf { it.isNotBlank() } ?: "iPad"
        ensureChannel()
        val notification = buildNotification(peerName)
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForegroundCompat()
        super.onDestroy()
    }

    private fun stopForegroundCompat() {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(NotificationManager::class.java) ?: return
            if (mgr.getNotificationChannel(CHANNEL_ID) == null) {
                val ch = NotificationChannel(
                    CHANNEL_ID,
                    "OPad Wing",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "Keeps OPad Wing dual-display input connection active"
                    setShowBadge(false)
                }
                mgr.createNotificationChannel(ch)
            }
        }
    }

    private fun buildNotification(peerName: String): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val contentPending = if (launchIntent != null) {
            PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        } else {
            null
        }

        val disconnectIntent = Intent(this, WingKeepaliveService::class.java).apply {
            action = disconnectAction(packageName)
        }
        val disconnectPending = PendingIntent.getService(
            this,
            1,
            disconnectIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setContentTitle("OPad Wing")
            .setContentText("Connected to $peerName")
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(
                    null,
                    "Disconnect",
                    disconnectPending,
                ).build(),
            )
        if (contentPending != null) {
            builder.setContentIntent(contentPending)
        }
        return builder.build()
    }

    companion object {
        private const val CHANNEL_ID = "opad_wing_keepalive"
        private const val NOTIFICATION_ID = 8492
        private const val EXTRA_PEER_NAME = "peer_name"

        @Volatile
        private var onDisconnectCallback: (() -> Unit)? = null

        fun disconnectAction(packageName: String): String =
            "$packageName.ACTION_WING_DISCONNECT"

        fun start(context: Context, peerName: String, onDisconnect: () -> Unit) {
            onDisconnectCallback = onDisconnect
            val intent = Intent(context, WingKeepaliveService::class.java).apply {
                putExtra(EXTRA_PEER_NAME, peerName)
            }
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            }
        }

        fun stop(context: Context) {
            onDisconnectCallback = null
            runCatching {
                context.stopService(Intent(context, WingKeepaliveService::class.java))
            }
        }
    }
}
