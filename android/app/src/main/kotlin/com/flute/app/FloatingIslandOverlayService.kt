package com.flute.app

import android.animation.ValueAnimator
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.transition.TransitionManager
import android.util.LruCache
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import kotlin.math.abs

/**
 * Native Android top-center Floating Island capsule overlay positioned near
 * the front camera cutout.
 *
 * Strictly auto-hides while Flute is in the foreground (never duplicating the
 * in-app Mini-Player), removes itself when playback stops or when disabled,
 * and allows tap-to-expand transport controls and swipe-up dismissal.
 */
class FloatingIslandOverlayService : Service() {

    companion object {
        @Volatile
        private var isEnabled: Boolean = false

        @Volatile
        private var isAppForeground: Boolean = true

        @Volatile
        private var isPlaying: Boolean = false

        @Volatile
        private var hasTrack: Boolean = false

        @Volatile
        private var currentTitle: String = ""

        @Volatile
        private var currentArtist: String = ""

        @Volatile
        private var currentArtworkUrl: String? = null

        @Volatile
        private var currentTrackKey: String = ""

        @Volatile
        private var temporarilyDismissed: Boolean = false

        @Volatile
        var transportActionHandler: ((String) -> Unit)? = null

        @Volatile
        private var activeInstance: FloatingIslandOverlayService? = null

        private val mainHandler = Handler(Looper.getMainLooper())
        private val artExecutor = Executors.newSingleThreadExecutor()
        private val artCache = object : LruCache<String, Bitmap>(6) {}

        fun canDrawOverlay(context: Context): Boolean {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                Settings.canDrawOverlays(context)
            } else {
                true
            }
        }

        fun setEnabled(context: Context, enabled: Boolean) {
            isEnabled = enabled
            if (!enabled) {
                temporarilyDismissed = false
            }
            syncOverlayLifecycle(context.applicationContext)
        }

        fun setForegroundState(context: Context, foreground: Boolean) {
            isAppForeground = foreground
            if (foreground) {
                temporarilyDismissed = false
            }
            syncOverlayLifecycle(context.applicationContext)
        }

        fun dismiss(context: Context) {
            temporarilyDismissed = true
            syncOverlayLifecycle(context.applicationContext)
        }

        fun forceStop(context: Context) {
            val appContext = context.applicationContext
            temporarilyDismissed = true
            isPlaying = false
            hasTrack = false
            currentTrackKey = ""
            emitVivoSuperXMetadataIfApplicable(appContext)
            mainHandler.post {
                activeInstance?.removeOverlayView()
                try {
                    appContext.stopService(
                        Intent(appContext, FloatingIslandOverlayService::class.java),
                    )
                } catch (_: Throwable) {
                }
            }
        }

        fun updatePlayback(
            context: Context,
            title: String,
            artist: String,
            artworkUrl: String?,
            playing: Boolean,
            trackActive: Boolean,
        ) {
            val nextKey = "$title|$artist|${artworkUrl ?: ""}"
            if (nextKey != currentTrackKey && trackActive) {
                temporarilyDismissed = false
            }
            currentTrackKey = nextKey
            currentTitle = title
            currentArtist = artist
            currentArtworkUrl = artworkUrl
            isPlaying = playing
            hasTrack = trackActive

            emitVivoSuperXMetadataIfApplicable(context.applicationContext)
            syncOverlayLifecycle(context.applicationContext)
        }

        private fun shouldDisplay(context: Context): Boolean {
            return isEnabled &&
                !isAppForeground &&
                hasTrack &&
                currentTitle.isNotBlank() &&
                !temporarilyDismissed &&
                canDrawOverlay(context)
        }

        private fun syncOverlayLifecycle(appContext: Context) {
            mainHandler.post {
                val display = shouldDisplay(appContext)
                val instance = activeInstance
                if (!display) {
                    instance?.removeOverlayView()
                    if (!isEnabled || !hasTrack) {
                        try {
                            appContext.stopService(
                                Intent(appContext, FloatingIslandOverlayService::class.java),
                            )
                        } catch (_: Throwable) {
                        }
                    }
                    return@post
                }

                if (instance != null) {
                    instance.ensureOverlayAttached()
                    instance.bindContent()
                } else {
                    try {
                        appContext.startService(
                            Intent(appContext, FloatingIslandOverlayService::class.java),
                        )
                    } catch (_: Throwable) {
                    }
                }
            }
        }

        /**
         * Layer 1 best-effort Vivo OriginOS SuperX broadcast hook so OriginOS
         * devices also receive rich capsule metadata extras when audio runs.
         */
        private fun emitVivoSuperXMetadataIfApplicable(context: Context) {
            val brand = Build.BRAND.orEmpty().lowercase()
            val manufacturer = Build.MANUFACTURER.orEmpty().lowercase()
            if (!brand.contains("vivo") &&
                !brand.contains("iqoo") &&
                !manufacturer.contains("vivo")
            ) {
                return
            }
            try {
                val intent = Intent("com.vivo.upslide.intent.action.MEDIA_STATE_CHANGED").apply {
                    putExtra("notification.superx.media.enable", hasTrack)
                    putExtra("notification.superx.scene", "music")
                    putExtra("notification.superx.operation", if (isPlaying) 1 else 2)
                    putExtra("notification.superx.title", currentTitle)
                    putExtra("notification.superx.subtitle", currentArtist)
                    putExtra("packageName", context.packageName)
                }
                context.sendBroadcast(intent)
            } catch (_: Throwable) {
                // Strictly best-effort on Vivo/iQOO ROMs.
            }
        }
    }

    private var windowManager: WindowManager? = null
    private var rootContainer: FrameLayout? = null
    private var pillLayout: LinearLayout? = null
    private var collapsedRow: LinearLayout? = null
    private var expandedColumn: LinearLayout? = null
    private var collapsedArtView: ImageView? = null
    private var expandedArtView: ImageView? = null
    private var titleText: TextView? = null
    private var artistText: TextView? = null
    private var playPauseBtn: ImageButton? = null
    private val eqBars = ArrayList<View>(3)
    private var eqAnimator: ValueAnimator? = null
    private var expanded: Boolean = false
    private var loadedArtworkUrl: String? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (shouldDisplay(applicationContext)) {
            ensureOverlayAttached()
            bindContent()
        } else {
            removeOverlayView()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        removeOverlayView()
        if (activeInstance === this) {
            activeInstance = null
        }
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        temporarilyDismissed = true
        isPlaying = false
        hasTrack = false
        currentTrackKey = ""
        emitVivoSuperXMetadataIfApplicable(applicationContext)
        removeOverlayView()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun dp(value: Int): Int {
        val density = resources.displayMetrics.density
        return (value * density).toInt()
    }

    private fun statusBarOffsetPx(): Int {
        val resId = resources.getIdentifier("status_bar_height", "dimen", "android")
        val barHeight = if (resId > 0) resources.getDimensionPixelSize(resId) else dp(28)
        return (barHeight * 0.22f).toInt().coerceAtLeast(dp(6))
    }

    private fun ensureOverlayAttached() {
        if (rootContainer != null || windowManager == null) {
            return
        }

        val root = FrameLayout(this)
        val pill = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(24).toFloat()
                setColor(Color.parseColor("#F5050508"))
                setStroke(dp(1), Color.parseColor("#2BFFFFFF"))
            }
            elevation = dp(12).toFloat()
            clipToPadding = false
            setPadding(dp(10), dp(6), dp(12), dp(6))
        }

        // Collapsed capsule row (rounded album art + animated equalizer)
        val collapsed = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val smallArt = createRoundedArtImage(dp(24), dp(12))
        val eqRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            setPadding(dp(10), 0, dp(2), 0)
        }
        eqBars.clear()
        val barHeights = intArrayOf(dp(10), dp(16), dp(12))
        for (i in 0..2) {
            val bar = View(this).apply {
                background = GradientDrawable().apply {
                    cornerRadius = dp(2).toFloat()
                    setColor(Color.parseColor("#2CF6B3"))
                }
            }
            val lp = LinearLayout.LayoutParams(dp(3), barHeights[i]).apply {
                if (i > 0) marginStart = dp(2)
            }
            eqBars.add(bar)
            eqRow.addView(bar, lp)
        }
        collapsed.addView(smallArt)
        collapsed.addView(eqRow)

        // Expanded capsule panel (title, artist, Previous / Play-Pause / Next)
        val expandedPanel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            minimumWidth = dp(276)
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        val topRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val largeArt = createRoundedArtImage(dp(44), dp(12))
        val textCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), 0, dp(6), 0)
        }
        val title = TextView(this).apply {
            setTextColor(Color.parseColor("#F5F5F7"))
            textSize = 14f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val artist = TextView(this).apply {
            setTextColor(Color.parseColor("#8E8E9A"))
            textSize = 12f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        textCol.addView(title)
        textCol.addView(artist)

        val collapseBtn = ImageButton(this).apply {
            setBackgroundColor(Color.TRANSPARENT)
            setImageResource(android.R.drawable.arrow_up_float)
            setColorFilter(Color.parseColor("#8E8E9A"))
            contentDescription = "Collapse"
            setOnClickListener {
                toggleExpanded(false)
            }
        }
        topRow.addView(largeArt)
        topRow.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        topRow.addView(collapseBtn, LinearLayout.LayoutParams(dp(32), dp(32)))

        val controlsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, dp(2))
        }
        val prevBtn = createControlButton(android.R.drawable.ic_media_previous, "Previous") {
            dispatchAction("previous", KeyEvent.KEYCODE_MEDIA_PREVIOUS)
        }
        val playBtn = createControlButton(android.R.drawable.ic_media_pause, "Play or Pause", accent = true) {
            dispatchAction("playPause", KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        }
        val nextBtn = createControlButton(android.R.drawable.ic_media_next, "Next") {
            dispatchAction("next", KeyEvent.KEYCODE_MEDIA_NEXT)
        }
        controlsRow.addView(prevBtn, LinearLayout.LayoutParams(dp(46), dp(36)))
        controlsRow.addView(
            playBtn,
            LinearLayout.LayoutParams(dp(56), dp(38)).apply {
                marginStart = dp(12)
                marginEnd = dp(12)
            },
        )
        controlsRow.addView(nextBtn, LinearLayout.LayoutParams(dp(46), dp(36)))

        expandedPanel.addView(topRow)
        expandedPanel.addView(controlsRow)

        pill.addView(collapsed)
        pill.addView(expandedPanel)
        root.addView(pill)

        attachDragAndTapGesture(pill)

        val windowType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            windowType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            y = statusBarOffsetPx()
        }

        try {
            windowManager?.addView(root, params)
            rootContainer = root
            pillLayout = pill
            collapsedRow = collapsed
            expandedColumn = expandedPanel
            collapsedArtView = smallArt
            expandedArtView = largeArt
            titleText = title
            artistText = artist
            playPauseBtn = playBtn
        } catch (_: Throwable) {
            rootContainer = null
        }
    }

    private fun createRoundedArtImage(sizePx: Int, radiusPx: Int): ImageView {
        return ImageView(this).apply {
            layoutParams = LinearLayout.LayoutParams(sizePx, sizePx)
            scaleType = ImageView.ScaleType.CENTER_CROP
            setBackgroundColor(Color.parseColor("#181820"))
            setImageResource(R.mipmap.ic_launcher)
            clipToOutline = true
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, radiusPx.toFloat())
                }
            }
        }
    }

    private fun createControlButton(
        iconRes: Int,
        label: String,
        accent: Boolean = false,
        onClick: () -> Unit,
    ): ImageButton {
        return ImageButton(this).apply {
            contentDescription = label
            setImageResource(iconRes)
            if (accent) {
                background = GradientDrawable().apply {
                    cornerRadius = dp(19).toFloat()
                    setColor(Color.parseColor("#2CF6B3"))
                }
                setColorFilter(Color.parseColor("#080B12"))
            } else {
                background = GradientDrawable().apply {
                    cornerRadius = dp(18).toFloat()
                    setColor(Color.parseColor("#1D1D26"))
                }
                setColorFilter(Color.parseColor("#F5F5F7"))
            }
            setOnClickListener { onClick() }
        }
    }

    private fun attachDragAndTapGesture(target: View) {
        var downY = 0f
        var downX = 0f
        var dragged = false
        val dismissThreshold = dp(26).toFloat()
        val tapSlop = dp(8).toFloat()

        target.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    dragged = false
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    val dy = event.rawY - downY
                    val dx = event.rawX - downX
                    if (abs(dy) > tapSlop || abs(dx) > tapSlop) {
                        dragged = true
                    }
                    if (dy < -dismissThreshold) {
                        temporarilyDismissed = true
                        expanded = false
                        removeOverlayView()
                        return@setOnTouchListener true
                    }
                    true
                }

                MotionEvent.ACTION_UP -> {
                    if (!dragged) {
                        toggleExpanded(!expanded)
                    }
                    true
                }

                else -> false
            }
        }
    }

    private fun toggleExpanded(nextExpanded: Boolean) {
        expanded = nextExpanded
        val container = pillLayout ?: return
        try {
            TransitionManager.beginDelayedTransition(container)
        } catch (_: Throwable) {
        }
        collapsedRow?.visibility = if (expanded) View.GONE else View.VISIBLE
        expandedColumn?.visibility = if (expanded) View.VISIBLE else View.GONE
        container.setPadding(
            dp(if (expanded) 14 else 10),
            dp(if (expanded) 10 else 6),
            dp(if (expanded) 14 else 12),
            dp(if (expanded) 10 else 6),
        )
    }

    private fun bindContent() {
        titleText?.text = currentTitle
        artistText?.text = if (currentArtist.isNotBlank()) currentArtist else "Flute"
        playPauseBtn?.setImageResource(
            if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
        )
        updateEqualizerAnimation()
        loadArtworkIntoViews(currentArtworkUrl)
    }

    private fun updateEqualizerAnimation() {
        if (!isPlaying || expanded) {
            eqAnimator?.cancel()
            eqAnimator = null
            if (eqBars.size == 3) {
                setEqHeights(dp(6), dp(9), dp(7))
            }
            return
        }
        if (eqAnimator?.isRunning == true) {
            return
        }
        eqAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 680L
            repeatMode = ValueAnimator.REVERSE
            repeatCount = ValueAnimator.INFINITE
            interpolator = LinearInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                val h1 = dp(6) + (t * dp(10)).toInt()
                val h2 = dp(16) - (t * dp(8)).toInt()
                val h3 = dp(8) + ((1f - t) * dp(9)).toInt()
                setEqHeights(h1, h2, h3)
            }
            start()
        }
    }

    private fun setEqHeights(h1: Int, h2: Int, h3: Int) {
        if (eqBars.size < 3) return
        val heights = intArrayOf(h1, h2, h3)
        for (i in 0..2) {
            val bar = eqBars[i]
            val lp = bar.layoutParams
            if (lp.height != heights[i]) {
                lp.height = heights[i]
                bar.layoutParams = lp
            }
        }
    }

    private fun loadArtworkIntoViews(url: String?) {
        val trimmed = url?.trim()
        if (trimmed.isNullOrEmpty()) {
            loadedArtworkUrl = null
            collapsedArtView?.setImageResource(R.mipmap.ic_launcher)
            expandedArtView?.setImageResource(R.mipmap.ic_launcher)
            return
        }
        if (trimmed == loadedArtworkUrl) {
            return
        }
        loadedArtworkUrl = trimmed
        val cached = artCache.get(trimmed)
        if (cached != null) {
            collapsedArtView?.setImageBitmap(cached)
            expandedArtView?.setImageBitmap(cached)
            return
        }

        artExecutor.execute {
            val bmp = fetchScaledBitmap(trimmed)
            if (bmp != null) {
                artCache.put(trimmed, bmp)
                mainHandler.post {
                    if (currentArtworkUrl?.trim() == trimmed) {
                        collapsedArtView?.setImageBitmap(bmp)
                        expandedArtView?.setImageBitmap(bmp)
                    }
                }
            }
        }
    }

    private fun fetchScaledBitmap(rawUrl: String): Bitmap? {
        var connection: HttpURLConnection? = null
        return try {
            connection = (URL(rawUrl).openConnection() as? HttpURLConnection)?.apply {
                connectTimeout = 2500
                readTimeout = 2500
                instanceFollowRedirects = true
                connect()
            }
            val code = connection?.responseCode ?: return null
            if (code !in 200..299) {
                return null
            }
            connection.inputStream.use { stream ->
                val bytes = stream.readBytes()
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                while (bounds.outWidth / sample > 128 || bounds.outHeight / sample > 128) {
                    sample *= 2
                }
                val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            }
        } catch (_: Throwable) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun dispatchAction(actionName: String, fallbackKeyCode: Int) {
        val handler = transportActionHandler
        if (handler != null) {
            handler(actionName)
            return
        }
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        audioManager.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, fallbackKeyCode))
        audioManager.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, fallbackKeyCode))
    }

    private fun removeOverlayView() {
        eqAnimator?.cancel()
        eqAnimator = null
        expanded = false
        val container = rootContainer ?: return
        try {
            windowManager?.removeViewImmediate(container)
        } catch (_: Throwable) {
            try {
                windowManager?.removeView(container)
            } catch (_: Throwable) {
            }
        }
        rootContainer = null
        pillLayout = null
        collapsedRow = null
        expandedColumn = null
        collapsedArtView = null
        expandedArtView = null
        titleText = null
        artistText = null
        playPauseBtn = null
        eqBars.clear()
        loadedArtworkUrl = null
    }
}
