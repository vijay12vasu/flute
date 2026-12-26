package com.flute.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.audiofx.LoudnessEnhancer
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognizerIntent
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlin.math.sqrt

class MainActivity : AudioServiceActivity() {

    companion object {
        private const val VOICE_SEARCH_REQUEST_CODE = 4201
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var islandChannel: MethodChannel? = null
    private var widgetsChannel: MethodChannel? = null
    private var shortcutsChannel: MethodChannel? = null
    private var voiceChannel: MethodChannel? = null
    private var deviceChannel: MethodChannel? = null
    private var newPipeChannel: MethodChannel? = null
    private var shareIntentChannel: MethodChannel? = null

    private var pendingVoiceResult: MethodChannel.Result? = null
    private var pendingShortcutRoute: String? = null
    private var pendingSharedText: String? = null
    private var loudnessEnhancer: LoudnessEnhancer? = null
    private var loudnessSessionId: Int? = null

    private var sensorManager: SensorManager? = null
    private var shakeListener: SensorEventListener? = null
    private var shakeSink: EventChannel.EventSink? = null

    private var audioManager: AudioManager? = null
    private var audioDeviceCallback: AudioDeviceCallback? = null
    private var audioDeviceSink: EventChannel.EventSink? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        WindowInsetsControllerCompat(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { splashScreenView ->
                splashScreenView.animate()
                    .alpha(0f)
                    .scaleX(1.04f)
                    .scaleY(1.04f)
                    .setDuration(220L)
                    .setInterpolator(DecelerateInterpolator())
                    .withEndAction {
                        splashScreenView.remove()
                    }
                    .start()
            }
        }
        pendingSharedText = extractSharedText(intent)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                @Suppress("DEPRECATION")
                val display = windowManager.defaultDisplay
                val active = display?.mode
                val preferred = if (display != null && active != null) {
                    display.supportedModes
                        .filter {
                            it.physicalWidth == active.physicalWidth &&
                                it.physicalHeight == active.physicalHeight
                        }
                        .maxByOrNull { it.refreshRate }
                } else {
                    null
                }
                if (preferred != null &&
                    active != null &&
                    preferred.modeId != active.modeId &&
                    preferred.refreshRate > active.refreshRate
                ) {
                    val params = window.attributes
                    params.preferredDisplayModeId = preferred.modeId
                    window.attributes = params
                }
            } catch (_: Throwable) {
                // Keep system display refresh mode when LTPO policies disallow override.
            }
        }
        extractShortcutRoute(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val sharedText = extractSharedText(intent)
        if (sharedText != null) {
            pendingSharedText = sharedText
            shareIntentChannel?.invokeMethod("onSharedText", sharedText)
        }
        val route = extractShortcutRoute(intent)
        if (!route.isNullOrBlank()) {
            shortcutsChannel?.invokeMethod("onShortcutRoute", route)
        }
    }

    private fun extractShortcutRoute(intent: Intent?): String? {
        val route = intent?.getStringExtra("flute_shortcut_route")
        if (!route.isNullOrBlank()) {
            pendingShortcutRoute = route
        }
        return route
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val shareChannel = MethodChannel(messenger, "com.flute.app/share_intent")
        shareIntentChannel = shareChannel
        shareChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialSharedText" -> {
                    val value = pendingSharedText
                    pendingSharedText = null
                    result.success(value)
                }
                else -> result.notImplemented()
            }
        }

        // 1. Floating Island Overlay Channel
        val channel = MethodChannel(messenger, "com.flute.app/floating_island")
        islandChannel = channel
        FloatingIslandOverlayService.transportActionHandler = { action ->
            mainHandler.post {
                islandChannel?.invokeMethod("onTransportAction", action)
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(true)
                "hasOverlayPermission" -> result.success(
                    FloatingIslandOverlayService.canDrawOverlay(this),
                )
                "requestOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                        !Settings.canDrawOverlays(this)
                    ) {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName"),
                        )
                        startActivity(intent)
                    }
                    result.success(FloatingIslandOverlayService.canDrawOverlay(this))
                }
                "setEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    FloatingIslandOverlayService.setEnabled(this, enabled)
                    result.success(null)
                }
                "setAppForegroundState" -> {
                    val foreground = call.argument<Boolean>("foreground") ?: true
                    FloatingIslandOverlayService.setForegroundState(this, foreground)
                    result.success(null)
                }
                "dismiss" -> {
                    FloatingIslandOverlayService.dismiss(this)
                    result.success(null)
                }
                "updatePlaybackState" -> {
                    FloatingIslandOverlayService.updatePlayback(
                        context = this,
                        title = call.argument<String>("title").orEmpty(),
                        artist = call.argument<String>("artist").orEmpty(),
                        artworkUrl = call.argument<String>("artworkUrl"),
                        playing = call.argument<Boolean>("isPlaying") ?: false,
                        trackActive = call.argument<Boolean>("hasTrack") ?: false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 2. Home Screen Widgets Channel (4x1 & 4x2)
        val wChannel = MethodChannel(messenger, "com.flute.app/widgets")
        widgetsChannel = wChannel
        FluteWidgetUpdater.widgetActionCallback = { action ->
            mainHandler.post {
                widgetsChannel?.invokeMethod("onWidgetAction", action)
            }
        }
        wChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateWidgetState" -> {
                    FluteWidgetUpdater.saveAndRefresh(
                        context = this,
                        title = call.argument<String>("title").orEmpty(),
                        artist = call.argument<String>("artist").orEmpty(),
                        artworkUrl = call.argument<String>("artworkUrl"),
                        isPlaying = call.argument<Boolean>("isPlaying") ?: false,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 3. Launcher Quick Shortcuts Channel
        val sChannel = MethodChannel(messenger, "com.flute.app/app_shortcuts")
        shortcutsChannel = sChannel
        sChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumePendingShortcut" -> {
                    val value = pendingShortcutRoute
                    pendingShortcutRoute = null
                    result.success(value)
                }
                "updateDynamicPlaylistShortcut" -> {
                    val playlistId = call.argument<Int>("playlistId")
                    val playlistName = call.argument<String>("playlistName")
                    updateTopPlaylistShortcut(playlistId, playlistName)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 4. Hands-Free Voice Search Channel
        val vChannel = MethodChannel(messenger, "com.flute.app/voice_search")
        voiceChannel = vChannel
        vChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startVoiceRecognition" -> {
                    if (pendingVoiceResult != null) {
                        result.error("busy", "Voice recognition already active.", null)
                        return@setMethodCallHandler
                    }
                    val prompt = call.argument<String>("prompt") ?: "Say a song or artist"
                    val speechIntent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                        putExtra(
                            RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                            RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                        )
                        putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
                        putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                    }
                    if (speechIntent.resolveActivity(packageManager) == null) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    pendingVoiceResult = result
                    @Suppress("DEPRECATION")
                    startActivityForResult(speechIntent, VOICE_SEARCH_REQUEST_CODE)
                }
                else -> result.notImplemented()
            }
        }

        // 5. Device Features Channel (Network transport, LoudnessEnhancer, AudioDevice, Share, Wake)
        val dChannel = MethodChannel(messenger, "com.flute.app/device_features")
        deviceChannel = dChannel
        dChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getNetworkTransport" -> result.success(detectNetworkTransport())
                "setLoudnessNormalization" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val sessionId = call.argument<Int>("audioSessionId")
                    applyVolumeNormalization(enabled, sessionId)
                    result.success(null)
                }
                "getActiveAudioDevice" -> result.success(detectActiveAudioDevice())
                "getMediaVolume" -> result.success(readNormalizedMediaVolume())
                "setMediaVolume" -> {
                    val v = (call.argument<Double>("volume") ?: 0.7).toFloat()
                    applyNormalizedMediaVolume(v)
                    result.success(null)
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    mainHandler.post {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(null)
                }
                "shareText" -> {
                    val text = call.argument<String>("text").orEmpty()
                    val subject = call.argument<String>("subject") ?: "Listen on Flute"
                    val shareIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_SUBJECT, subject)
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(shareIntent, "Share via"))
                    result.success(true)
                }
                "shareImageBytes" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val fileName = call.argument<String>("fileName") ?: "flute_card.png"
                    val caption = call.argument<String>("caption").orEmpty()
                    if (bytes == null || bytes.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val outFile = File(cacheDir, fileName)
                        FileOutputStream(outFile).use { it.write(bytes) }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            outFile,
                        )
                        val shareIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "image/png"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            if (caption.isNotBlank()) {
                                putExtra(Intent.EXTRA_TEXT, caption)
                            }
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(shareIntent, "Share Lyric Card"))
                        result.success(true)
                    } catch (_: Throwable) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 6. Accelerometer Shake EventChannel
        EventChannel(messenger, "com.flute.app/shake_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    shakeSink = events
                    startShakeDetector()
                }
                override fun onCancel(arguments: Any?) {
                    stopShakeDetector()
                    shakeSink = null
                }
            },
        )

        // 7. Audio Output Device EventChannel
        EventChannel(messenger, "com.flute.app/audio_device_events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    audioDeviceSink = events
                    startAudioDeviceWatcher()
                }
            override fun onCancel(arguments: Any?) {
                stopAudioDeviceWatcher()
                audioDeviceSink = null
            }
        },
        )

        // 8. Native NewPipeExtractor Bridge Channel
        val npChannel = MethodChannel(messenger, "com.flute.app/newpipe")
        newPipeChannel = npChannel
        npChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "search" -> {
                    val query = call.argument<String>("query").orEmpty()
                    val service = call.argument<String>("service") ?: "youtube"
                    val limit = call.argument<Int>("limit") ?: 15
                    NewPipeBridge.searchAsync(query, service, limit) { items ->
                        mainHandler.post { result.success(items) }
                    }
                }
                "extractAudioStream" -> {
                    val url = call.argument<String>("url").orEmpty()
                    val preferLow = call.argument<Boolean>("preferLowBitrate") ?: false
                    val preferUltraLow = call.argument<Boolean>("preferUltraLowBitrate") ?: false
                    NewPipeBridge.extractAudioStreamAsync(url, preferLow, preferUltraLow) { data ->
                        mainHandler.post { result.success(data) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun extractSharedText(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_SEND ||
            intent.type?.substringBefore(';')?.trim() != "text/plain"
        ) {
            return null
        }
        @Suppress("DEPRECATION")
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()
        return text?.takeIf { it.isNotEmpty() }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == VOICE_SEARCH_REQUEST_CODE) {
            val callback = pendingVoiceResult
            pendingVoiceResult = null
            if (callback != null) {
                val spoken = if (resultCode == Activity.RESULT_OK) {
                    data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
                } else {
                    null
                }
                callback.success(spoken)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun updateTopPlaylistShortcut(playlistId: Int?, playlistName: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) {
            return
        }
        val shortcutManager = getSystemService(ShortcutManager::class.java) ?: return
        if (playlistId == null || playlistName.isNullOrBlank()) {
            shortcutManager.removeDynamicShortcuts(listOf("flute_top_playlist"))
            return
        }
        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            putExtra("flute_shortcut_route", "playlist:$playlistId")
        }
        val shortcut = ShortcutInfo.Builder(this, "flute_top_playlist")
            .setShortLabel(playlistName.take(18))
            .setLongLabel("Play $playlistName")
            .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
            .setIntent(intent)
            .build()
        shortcutManager.dynamicShortcuts = listOf(shortcut)
    }

    private fun detectNetworkTransport(): String {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return "unknown"
        val network = cm.activeNetwork ?: return "unknown"
        val caps = cm.getNetworkCapabilities(network) ?: return "unknown"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "unknown"
        }
    }

    private fun applyVolumeNormalization(enabled: Boolean, sessionId: Int?) {
        if (sessionId == null || sessionId <= 0) {
            try {
                loudnessEnhancer?.enabled = enabled
            } catch (_: Throwable) {}
            return
        }
        try {
            if (loudnessSessionId != sessionId) {
                loudnessEnhancer?.release()
                loudnessEnhancer = LoudnessEnhancer(sessionId)
                loudnessSessionId = sessionId
            }
            // Gentle +450 mB (~4.5 dB) target gain smoothing quiet tracks cleanly.
            loudnessEnhancer?.setTargetGain(if (enabled) 450 else 0)
            loudnessEnhancer?.enabled = enabled
        } catch (_: Throwable) {
            // Safe no-op on OEMs restricting audiofx session binding.
        }
    }

    private fun detectActiveAudioDevice(): String {
        val am = (audioManager ?: getSystemService(Context.AUDIO_SERVICE) as? AudioManager)
            ?.also { audioManager = it } ?: return "speaker"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val devices = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            for (d in devices) {
                when (d.type) {
                    AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                    AudioDeviceInfo.TYPE_BLE_HEADSET,
                    AudioDeviceInfo.TYPE_BLE_SPEAKER -> {
                        val name = d.productName?.toString()?.trim().orEmpty()
                        return if (name.isNotEmpty()) "bluetooth:$name" else "bluetooth"
                    }
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_USB_HEADSET -> return "wired"
                }
            }
        }
        return "speaker"
    }

    private fun readNormalizedMediaVolume(): Double {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return 0.7
        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val current = am.getStreamVolume(AudioManager.STREAM_MUSIC)
        return (current.toDouble() / max.toDouble()).coerceIn(0.0, 1.0)
    }

    private fun applyNormalizedMediaVolume(normalized: Float) {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val target = (normalized.coerceIn(0f, 1f) * max).toInt()
        am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
    }

    private fun startShakeDetector() {
        if (shakeListener != null) return
        val sm = (sensorManager ?: getSystemService(Context.SENSOR_SERVICE) as? SensorManager)
            ?.also { sensorManager = it } ?: return
        val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        var lastTriggerMs = 0L
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val x = event.values[0]
                val y = event.values[1]
                val z = event.values[2]
                val gForce = sqrt((x * x + y * y + z * z).toDouble()) / SensorManager.GRAVITY_EARTH
                val now = System.currentTimeMillis()
                if (gForce > 2.25 && now - lastTriggerMs > 1800) {
                    lastTriggerMs = now
                    mainHandler.post { shakeSink?.success(true) }
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        shakeListener = listener
        sm.registerListener(listener, accel, SensorManager.SENSOR_DELAY_UI)
    }

    private fun stopShakeDetector() {
        shakeListener?.let { sensorManager?.unregisterListener(it) }
        shakeListener = null
    }

    private fun startAudioDeviceWatcher() {
        val am = (audioManager ?: getSystemService(Context.AUDIO_SERVICE) as? AudioManager)
            ?.also { audioManager = it } ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && audioDeviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                    val isBt = addedDevices.any {
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                            it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                            it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER
                    }
                    mainHandler.post {
                        val active = detectActiveAudioDevice()
                        audioDeviceSink?.success(active)
                        if (isBt) {
                            audioDeviceSink?.success("connected:bluetooth")
                        }
                    }
                }
                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                    val wasBt = removedDevices.any {
                        it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                            it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                            it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER
                    }
                    mainHandler.post {
                        val active = detectActiveAudioDevice()
                        audioDeviceSink?.success(active)
                        if (wasBt && !active.startsWith("bluetooth")) {
                            audioDeviceSink?.success("disconnected:bluetooth")
                        }
                    }
                }
            }
            audioDeviceCallback = cb
            am.registerAudioDeviceCallback(cb, mainHandler)
        }
    }

    private fun stopAudioDeviceWatcher() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            audioDeviceCallback?.let { audioManager?.unregisterAudioDeviceCallback(it) }
            audioDeviceCallback = null
        }
    }

    override fun onStart() {
        super.onStart()
        FloatingIslandOverlayService.setForegroundState(this, true)
        try {
            startService(Intent(this, FluteTaskCleanupService::class.java))
        } catch (_: Throwable) {
        }
    }

    override fun onStop() {
        FloatingIslandOverlayService.setForegroundState(this, false)
        super.onStop()
    }

    override fun onDestroy() {
        stopShakeDetector()
        stopAudioDeviceWatcher()
        try {
            loudnessEnhancer?.release()
        } catch (_: Throwable) {}
        loudnessEnhancer = null
        FluteWidgetUpdater.widgetActionCallback = null
        FloatingIslandOverlayService.transportActionHandler = null
        islandChannel?.setMethodCallHandler(null)
        widgetsChannel?.setMethodCallHandler(null)
        shortcutsChannel?.setMethodCallHandler(null)
        voiceChannel?.setMethodCallHandler(null)
        deviceChannel?.setMethodCallHandler(null)
        newPipeChannel?.setMethodCallHandler(null)
        shareIntentChannel?.setMethodCallHandler(null)
        shareIntentChannel = null
        super.onDestroy()
    }
}
