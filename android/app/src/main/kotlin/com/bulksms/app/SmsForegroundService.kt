package com.bulksms.app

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
import android.os.PowerManager

/**
 * Pure JVM helper for normalizing foreground progress notification arguments.
 */
object ForegroundNotificationFormatter {
    const val DEFAULT_TITLE = "Bulk SMS"
    const val DEFAULT_TEXT = "Sending SMS..."

    data class Spec(
        val title: String,
        val text: String,
        val progress: Int?,
        val max: Int?,
    )

    fun normalize(
        title: String?,
        text: String?,
        progress: Int?,
        max: Int?,
    ): Spec {
        val safeTitle = title?.trim().orEmpty().ifEmpty { DEFAULT_TITLE }
        val safeText = text?.trim().orEmpty().ifEmpty { DEFAULT_TEXT }
        val safeMax = if (max != null && max > 0) max else null
        val safeProgress =
            if (safeMax != null && progress != null && progress >= 0) {
                progress.coerceAtMost(safeMax)
            } else {
                null
            }
        return Spec(
            title = safeTitle,
            text = safeText,
            progress = safeProgress,
            max = safeMax,
        )
    }
}

/**
 * Keeps queued SMS sending alive while locked or backgrounded using an API 23-35+
 * progress notification (`dataSync` on API 29+/34+) and a partial `WakeLock`
 * held exclusively while actively sending.
 *
 * Swiping the app from Recents triggers [onTaskRemoved], which releases the
 * `WakeLock`, stops the service, and destroys the cached `FlutterEngine`. Because
 * [onStartCommand] returns [Service.START_NOT_STICKY], sending never restarts.
 */
class SmsForegroundService : Service() {
    companion object {
        const val ACTION_START = "com.bulksms.app.action.START_FOREGROUND"
        const val ACTION_UPDATE = "com.bulksms.app.action.UPDATE_FOREGROUND"
        const val ACTION_STOP = "com.bulksms.app.action.STOP_FOREGROUND"

        const val EXTRA_TITLE = "extra_title"
        const val EXTRA_TEXT = "extra_text"
        const val EXTRA_PROGRESS = "extra_progress"
        const val EXTRA_MAX = "extra_max"

        const val CHANNEL_ID = "bulk_sms_sending"
        const val NOTIFICATION_ID = 1001
        private const val WAKE_LOCK_TAG = "com.bulksms.app:SmsQueueWakeLock"
        private const val MAX_WAKE_LOCK_MS = 2L * 60L * 60L * 1000L

        @Volatile
        var isForegroundActive: Boolean = false
            private set

        fun start(
            context: Context,
            title: String?,
            text: String?,
            progress: Int?,
            max: Int?,
        ) {
            val intent = buildIntent(context, ACTION_START, title, text, progress, max)
            isForegroundActive = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun update(
            context: Context,
            title: String?,
            text: String?,
            progress: Int?,
            max: Int?,
        ) {
            if (!isForegroundActive) {
                return
            }
            val intent = buildIntent(context, ACTION_UPDATE, title, text, progress, max)
            context.startService(intent)
        }

        fun stop(context: Context) {
            if (!isForegroundActive) {
                return
            }
            isForegroundActive = false
            val intent = Intent(context, SmsForegroundService::class.java).apply {
                action = ACTION_STOP
            }
            context.startService(intent)
        }

        private fun buildIntent(
            context: Context,
            action: String,
            title: String?,
            text: String?,
            progress: Int?,
            max: Int?,
        ): Intent {
            return Intent(context, SmsForegroundService::class.java).apply {
                this.action = action
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                if (progress != null) {
                    putExtra(EXTRA_PROGRESS, progress)
                }
                if (max != null) {
                    putExtra(EXTRA_MAX, max)
                }
            }
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureNotificationChannel()

        when (intent?.action) {
            ACTION_STOP -> {
                isForegroundActive = false
                releaseWakeLock()
                stopForegroundCompat()
                stopSelf()
            }
            ACTION_UPDATE -> {
                val spec = extractSpec(intent)
                val notification = buildNotification(spec)
                if (!isForegroundActive) {
                    isForegroundActive = true
                }
                startForegroundCompat(notification)
            }
            else -> {
                isForegroundActive = true
                val spec = extractSpec(intent)
                val notification = buildNotification(spec)
                startForegroundCompat(notification)
                acquireWakeLock()
            }
        }

        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        isForegroundActive = false
        releaseWakeLock()
        stopForegroundCompat()
        stopSelf()
        BulkSmsApplication.destroyCachedEngine(applicationContext)
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isForegroundActive = false
        releaseWakeLock()
        stopForegroundCompat()
        super.onDestroy()
    }

    private fun extractSpec(intent: Intent?): ForegroundNotificationFormatter.Spec {
        val progress =
            if (intent != null && intent.hasExtra(EXTRA_PROGRESS)) {
                intent.getIntExtra(EXTRA_PROGRESS, -1)
            } else {
                null
            }
        val max =
            if (intent != null && intent.hasExtra(EXTRA_MAX)) {
                intent.getIntExtra(EXTRA_MAX, 0)
            } else {
                null
            }
        return ForegroundNotificationFormatter.normalize(
            title = intent?.getStringExtra(EXTRA_TITLE),
            text = intent?.getStringExtra(EXTRA_TEXT),
            progress = progress,
            max = max,
        )
    }

    private fun acquireWakeLock() {
        val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        val current = wakeLock ?: powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            WAKE_LOCK_TAG,
        ).apply {
            setReferenceCounted(false)
            wakeLock = this
        }
        if (!current.isHeld) {
            current.acquire(MAX_WAKE_LOCK_MS)
        }
    }

    private fun releaseWakeLock() {
        val current = wakeLock ?: return
        try {
            if (current.isHeld) {
                current.release()
            }
        } catch (_: RuntimeException) {
            // WakeLock may already be released by timeout or system cleanup.
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) {
            return
        }
        val channel =
            NotificationChannel(
                CHANNEL_ID,
                "SMS Sending",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Displays progress while sending bulk SMS messages."
                setShowBadge(false)
            }
        manager.createNotificationChannel(channel)
    }

    @Suppress("DEPRECATION")
    private fun buildNotification(spec: ForegroundNotificationFormatter.Spec): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, CHANNEL_ID)
            } else {
                Notification.Builder(this)
                    .setPriority(Notification.PRIORITY_LOW)
            }

        builder
            .setContentTitle(spec.title)
            .setContentText(spec.text)
            .setSmallIcon(R.drawable.ic_stat_sms)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentIntent)

        if (spec.progress != null && spec.max != null) {
            builder.setProgress(spec.max, spec.progress, false)
        }

        return builder.build()
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            @Suppress("DEPRECATION")
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }
}
