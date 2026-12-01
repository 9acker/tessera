package chat.tessera.tessera

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Keeps a call alive while the app is in the background: Android cuts the
 * microphone and camera of apps without a foreground service of that type.
 * Started by the app (through MainActivity's "tessera/call_service" channel)
 * when a call connects, stopped when it ends.
 */
class CallService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    /** Swiped away: the call's UI and media are gone with the app, so is the
     * call. Leave it now (else the others wait for the missing heartbeats) and
     * stop showing "Call in progress". */
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopForeground(STOP_FOREGROUND_REMOVE)
        // Off the main thread (it waits for the server), then let go.
        Thread {
            NativeInit.leaveCalls()
            stopSelf()
        }.start()
        super.onTaskRemoved(rootIntent)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Call"
        val screen = intent?.getBooleanExtra(EXTRA_SCREEN, false) ?: false
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Ongoing calls", NotificationManager.IMPORTANCE_LOW)
        )
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(title)
            .setContentText(if (screen) "Sharing your screen" else "Call in progress")
            .setContentIntent(open)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_CALL)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Only the types whose permission was granted, or Android refuses.
            var types = 0
            if (granted(android.Manifest.permission.RECORD_AUDIO)) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            if (granted(android.Manifest.permission.CAMERA)) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            }
            // Sharing the screen (Android 14+ wants this type before capturing;
            // the user's consent comes first, from the app).
            if (screen && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            if (types == 0) {
                stopSelf()
                return START_NOT_STICKY
            }
            startForeground(NOTIFICATION_ID, notification, types)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    private fun granted(permission: String) =
        checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        private const val CHANNEL = "calls"
        private const val NOTIFICATION_ID = 7001
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_SCREEN = "screen"

        /** Starts the service, or updates it (e.g. [screen] sharing on or off). */
        fun start(context: Context, title: String, screen: Boolean = false) {
            val intent = Intent(context, CallService::class.java)
                .putExtra(EXTRA_TITLE, title)
                .putExtra(EXTRA_SCREEN, screen)
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallService::class.java))
        }
    }
}
