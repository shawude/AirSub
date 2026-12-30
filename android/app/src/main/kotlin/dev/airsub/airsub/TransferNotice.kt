package dev.airsub.airsub

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager

/** A live large transfer can outlast the activity's visible window. Never
 * start for idle listening, offline queues or a background-only wakeup. */
internal class TransferNotice : Service() {
    private val main = Handler(Looper.getMainLooper())
    private val stale = Runnable { finish() }
    private var lock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // The file can finish between startForegroundService and this callback.
        starting = false
        current = this
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "文件传输进度", NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false)
                    setSound(null, null)
                }
            )
        }
        try {
            startForeground(ID, buildNotice())
            if (jobs.isEmpty()) {
                finish()
            } else {
                lock = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AirSub:ActiveTransfer")
                    .apply { setReferenceCounted(false) }
                keepAlive()
            }
        } catch (_: RuntimeException) {
            finish()
        }
        return START_NOT_STICKY
    }

    private fun keepAlive() {
        // A bounded CPU lock, never a screen lock. Both the service and
        // the lock expire even if the Flutter engine exits unexpectedly.
        lock?.acquire(90_000L)
        main.removeCallbacks(stale)
        main.postDelayed(stale, 85_000L)
    }

    @Suppress("DEPRECATION")
    private fun buildNotice(): Notification {
        val progress = jobs.values.firstOrNull()
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this)
        val target = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .setAction(MainActivity.OPEN_CHAT).putExtra("peer", progress?.peer.orEmpty())
        val tap = PendingIntent.getActivity(
            this, ID, target, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val title = if (jobs.size > 1) "同频 · 正在互传" else progress?.title ?: "同频"
        return builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setContentTitle(title)
            .setContentText(jobs.values.joinToString("   ") { it.detail })
            .setProgress(100, progress?.percent ?: 0, jobs.size > 1)
            .setContentIntent(tap).setOngoing(true).setOnlyAlertOnce(true)
            .setShowWhen(false).setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPriority(Notification.PRIORITY_LOW)
            .build()
    }

    private fun publish() {
        keepAlive()
        getSystemService(NotificationManager::class.java).notify(ID, buildNotice())
    }

    private fun finish() {
        if (current === this) current = null
        main.removeCallbacks(stale)
        if (lock?.isHeld == true) lock?.release()
        lock = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        jobs.clear()
        finish()
    }

    override fun onDestroy() {
        if (current === this) current = null
        main.removeCallbacks(stale)
        if (lock?.isHeld == true) lock?.release()
        lock = null
        super.onDestroy()
    }

    data class Progress(val peer: String, val title: String, val detail: String, val percent: Int)

    companion object {
        private const val CHANNEL = "airsub.progress"
        private const val ID = 2731
        private var current: TransferNotice? = null
        private var starting = false
        private val jobs = linkedMapOf<String, Progress>()

        // Called on the main thread by the activity's Flutter method channel.
        fun update(context: Context, visible: Boolean, id: String, value: Progress?) {
            if (value == null) jobs.remove(id) else jobs[id] = value
            if (jobs.isEmpty()) {
                current?.finish()
            } else if (current != null) {
                current?.publish()
            } else if (visible && !starting) {
                starting = true
                val intent = Intent(context, TransferNotice::class.java)
                try {
                    if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                    else context.startService(intent)
                } catch (_: RuntimeException) {
                    // Android may disallow a start right as focus changes.
                    starting = false
                }
            }
        }

        fun clear() {
            jobs.clear()
            current?.finish()
        }
    }
}
