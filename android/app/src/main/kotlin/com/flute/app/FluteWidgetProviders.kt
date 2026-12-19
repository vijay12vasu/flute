package com.flute.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.widget.RemoteViews
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

object FluteWidgetUpdater {
    private const val PREFS = "flute_widget_prefs"
    private const val KEY_TITLE = "title"
    private const val KEY_ARTIST = "artist"
    private const val KEY_PLAYING = "is_playing"
    private const val KEY_ART_URL = "artwork_url"

    const val ACTION_PLAY_PAUSE = "com.flute.app.widget.ACTION_PLAY_PAUSE"
    const val ACTION_NEXT = "com.flute.app.widget.ACTION_NEXT"
    const val ACTION_PREV = "com.flute.app.widget.ACTION_PREV"

    private val ioExecutor = Executors.newSingleThreadExecutor()
    var widgetActionCallback: ((String) -> Unit)? = null

    fun saveAndRefresh(
        context: Context,
        title: String,
        artist: String,
        artworkUrl: String?,
        isPlaying: Boolean,
    ) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val previousArtUrl = prefs.getString(KEY_ART_URL, null)
        prefs.edit()
            .putString(KEY_TITLE, title.ifBlank { "Flute" })
            .putString(KEY_ARTIST, artist.ifBlank { "Tap to play music" })
            .putBoolean(KEY_PLAYING, isPlaying)
            .putString(KEY_ART_URL, artworkUrl)
            .apply()

        updateAllWidgets(context)

        val cleanUrl = artworkUrl?.trim().orEmpty()
        if (cleanUrl.isNotEmpty() && cleanUrl != previousArtUrl) {
            ioExecutor.execute {
                downloadWidgetArt(context.applicationContext, cleanUrl)
                updateAllWidgets(context.applicationContext)
            }
        }
    }

    fun updateAllWidgets(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        val ids4x1 = manager.getAppWidgetIds(
            ComponentName(context, FluteWidget4x1Provider::class.java),
        )
        if (ids4x1.isNotEmpty()) {
            for (id in ids4x1) {
                manager.updateAppWidget(
                    id,
                    buildViews(context, R.layout.flute_widget_4x1),
                )
            }
        }
        val ids4x2 = manager.getAppWidgetIds(
            ComponentName(context, FluteWidget4x2Provider::class.java),
        )
        if (ids4x2.isNotEmpty()) {
            for (id in ids4x2) {
                manager.updateAppWidget(
                    id,
                    buildViews(context, R.layout.flute_widget_4x2),
                )
            }
        }
    }

    private fun buildViews(context: Context, layoutId: Int): RemoteViews {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val title = prefs.getString(KEY_TITLE, "Flute") ?: "Flute"
        val artist = prefs.getString(KEY_ARTIST, "Tap to play music") ?: "Tap to play music"
        val playing = prefs.getBoolean(KEY_PLAYING, false)
        val hasArtUrl = !prefs.getString(KEY_ART_URL, null).isNullOrBlank()

        val views = RemoteViews(context.packageName, layoutId)
        views.setTextViewText(R.id.widget_title, title)
        views.setTextViewText(R.id.widget_artist, artist)
        views.setImageViewResource(
            R.id.widget_btn_play_pause,
            if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
        )

        val cachedArtFile = File(context.cacheDir, "widget_art.png")
        if (hasArtUrl && cachedArtFile.exists()) {
            val bitmap = BitmapFactory.decodeFile(cachedArtFile.absolutePath)
            if (bitmap != null) {
                views.setImageViewBitmap(R.id.widget_artwork, bitmap)
            } else {
                views.setImageViewResource(R.id.widget_artwork, R.mipmap.ic_launcher)
            }
        } else {
            views.setImageViewResource(R.id.widget_artwork, R.mipmap.ic_launcher)
        }

        val openAppIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("flute_shortcut_route", "now_playing")
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        views.setOnClickPendingIntent(
            R.id.widget_root,
            PendingIntent.getActivity(context, layoutId, openAppIntent, flags),
        )

        views.setOnClickPendingIntent(
            R.id.widget_btn_prev,
            actionPendingIntent(context, ACTION_PREV, 101, flags),
        )
        views.setOnClickPendingIntent(
            R.id.widget_btn_play_pause,
            actionPendingIntent(context, ACTION_PLAY_PAUSE, 102, flags),
        )
        views.setOnClickPendingIntent(
            R.id.widget_btn_next,
            actionPendingIntent(context, ACTION_NEXT, 103, flags),
        )
        return views
    }

    private fun actionPendingIntent(
        context: Context,
        action: String,
        requestCode: Int,
        flags: Int,
    ): PendingIntent {
        val intent = Intent(context, FluteWidget4x1Provider::class.java).apply {
            this.action = action
        }
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    private fun downloadWidgetArt(context: Context, urlString: String) {
        try {
            val conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                connectTimeout = 4000
                readTimeout = 4000
            }
            conn.inputStream.use { stream ->
                val raw = BitmapFactory.decodeStream(stream) ?: return
                val scaled = Bitmap.createScaledBitmap(raw, 192, 192, true)
                val outFile = File(context.cacheDir, "widget_art.png")
                FileOutputStream(outFile).use { fos ->
                    scaled.compress(Bitmap.CompressFormat.PNG, 90, fos)
                }
            }
        } catch (_: Throwable) {
            // Leave fallback app icon quietly if network/image decode fails.
        }
    }
}

class FluteWidget4x1Provider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        FluteWidgetUpdater.updateAllWidgets(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            FluteWidgetUpdater.ACTION_PLAY_PAUSE ->
                FluteWidgetUpdater.widgetActionCallback?.invoke("play_pause")
            FluteWidgetUpdater.ACTION_NEXT ->
                FluteWidgetUpdater.widgetActionCallback?.invoke("next")
            FluteWidgetUpdater.ACTION_PREV ->
                FluteWidgetUpdater.widgetActionCallback?.invoke("prev")
        }
    }
}

class FluteWidget4x2Provider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        FluteWidgetUpdater.updateAllWidgets(context)
    }
}
