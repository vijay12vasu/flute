package com.flute.app

import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.ryanheise.audioservice.AudioService

/**
 * Lightweight START_NOT_STICKY safety-net watcher with `stopWithTask="false"`.
 *
 * Never stops audio on minimize/screen-off, and runs strictly when the user
 * swipes Flute out of Android Recent Apps to guarantee AudioService, media
 * notifications, and overlays are cleared cleanly on OEM ROMs.
 */
class FluteTaskCleanupService : Service() {

    private val handler = Handler(Looper.getMainLooper())

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        FloatingIslandOverlayService.forceStop(applicationContext)
        handler.postDelayed(
            {
                try {
                    stopService(Intent(applicationContext, AudioService::class.java))
                } catch (_: Throwable) {
                }
                try {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    nm?.cancelAll()
                } catch (_: Throwable) {
                }
                stopSelf()
            },
            180L,
        )
        super.onTaskRemoved(rootIntent)
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
