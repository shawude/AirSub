package dev.airsub.airsub

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Visible, user-selected background messaging. The activity keeps the
 * Flutter session alive when Home or Back places this task in the background.
 * Swiping the task away is an explicit exit. No boot receiver or idle CPU lock. */
internal class ConnectionNotice : Service() {
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            stopFromNotification()
            return START_NOT_STICKY
        }
        starting = false
        current = this
        try {
            val notice = buildNotice()
            when {
                Build.VERSION.SDK_INT >= 34 -> startForeground(
                    ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
                )
                Build.VERSION.SDK_INT >= 29 -> startForeground(
                    ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                )
                else -> startForeground(ID, notice)
            }
            if (session == null) finish()
        } catch (_: RuntimeException) {
            stopFromNotification()
        }
        return START_NOT_STICKY
    }

    @Suppress("DEPRECATION")
    private fun buildNotice(): Notification {
        val target = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .setAction(MainActivity.OPEN_CHAT).putExtra("peer", session?.peer.orEmpty())
        val tap = PendingIntent.getActivity(
            this, ID, target, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stop = PendingIntent.getService(
            this, ID, Intent(this, ConnectionNotice::class.java).setAction(STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this)
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(if (session?.online == true) "同频 · 局域网已连接" else "同频 · 等待设备上线")
            .setContentText("正在后台保持连接")
            .setContentIntent(tap).setOnlyAlertOnce(true).setOngoing(true).setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setPriority(Notification.PRIORITY_LOW).setVisibility(Notification.VISIBILITY_PRIVATE)
            .addAction(Notification.Action.Builder(null, "关闭常驻", stop).build())
            .build()
    }

    private fun stopFromNotification() {
        finish()
        listener?.get()?.invokeMethod("residentStopped", null)
    }

    private fun finish() {
        session = null
        if (current === this) current = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }

    private data class Session(val peer: String, val online: Boolean)

    companion object {
        private const val ID = 2741
        private const val STOP = "dev.airsub.airsub.STOP_RESIDENT"
        private const val CHANNEL = "airsub.connection"
        private var session: Session? = null
        private var current: ConnectionNotice? = null
        private var starting = false
        private var listener: WeakReference<MethodChannel>? = null

        fun update(context: Context, visible: Boolean, peer: String?, online: Boolean, channel: MethodChannel?): Boolean {
            if (peer.isNullOrEmpty()) {
                clear()
                return true
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) {
                clear()
                return false
            }
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(
                    CHANNEL, "后台连接", NotificationManager.IMPORTANCE_LOW
                ).apply {
                    setShowBadge(false)
                    setSound(null, null)
                })
                if (manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) {
                    clear()
                    return false
                }
            }
            val change = Session(peer, online)
            val service = current
            listener = channel?.let { WeakReference(it) }
            if (service != null) {
                if (session != change) {
                    session = change
                    manager.notify(ID, service.buildNotice())
                }
                return true
            }
            if (starting) {
                session = change
                return true
            }
            if (!visible) return false
            session = change
            starting = true
            return try {
                val intent = Intent(context, ConnectionNotice::class.java)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                else context.startService(intent)
                true
            } catch (_: RuntimeException) {
                starting = false
                session = null
                false
            }
        }

        fun clear() {
            session = null
            current?.finish()
            listener = null
        }
    }
}
