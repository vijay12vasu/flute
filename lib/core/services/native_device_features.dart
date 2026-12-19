import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native network transport category detected on Android.
enum FluteNetworkTransport { wifi, cellular, unknown }

/// Lightweight Flutter bridge for native Android ecosystem capabilities:
/// - Home Screen Widgets (`4x1` & `4x2`) metadata/artwork sync
/// - App-Icon Quick Shortcuts (top pinned playlist / route deep-links)
/// - Hands-Free Voice Search (`RecognizerIntent`)
/// - Active Network Transport (`wifi` vs `cellular`)
/// - Consistent Volume Normalization (`LoudnessEnhancer`)
/// - Per-Device Audio Output Route (`AudioDeviceCallback`)
/// - Accelerometer Shake Listener (Sleep Timer +10m)
/// - `FLAG_KEEP_SCREEN_ON` for Nightstand Mode
/// - System Share (`ACTION_SEND` text or PNG file via `FileProvider`)
///
/// Every method safely no-ops outside Android or inside headless unit tests.
class NativeDeviceFeatures {
  NativeDeviceFeatures._();

  static final NativeDeviceFeatures instance = NativeDeviceFeatures._();

  static const MethodChannel _deviceChannel = MethodChannel(
    'com.flute.app/device_features',
  );
  static const MethodChannel _widgetsChannel = MethodChannel(
    'com.flute.app/widgets',
  );
  static const MethodChannel _voiceChannel = MethodChannel(
    'com.flute.app/voice_search',
  );
  static const EventChannel _shakeChannel = EventChannel(
    'com.flute.app/shake_events',
  );
  static const EventChannel _audioDeviceChannel = EventChannel(
    'com.flute.app/audio_device_events',
  );
  static const MethodChannel _shortcutNavChannel = MethodChannel(
    'com.flute.app/app_shortcuts',
  );

  bool get _isAndroid => !kIsWeb && io.Platform.isAndroid;

  /// Dismisses the Android Floating Island overlay after playback is stopped.
  Future<void> hideFloatingIsland() async {
    if (!_isAndroid) return;
    try {
      await const MethodChannel('com.flute.app/floating_island')
          .invokeMethod<void>('dismiss');
    } catch (_) {}
  }

  /// Pushes current track & playing state to Android `4x1` and `4x2` Home
  /// Screen AppWidgets cleanly.
  Future<void> updateHomeWidgets({
    required String? title,
    required String? artist,
    required String? artworkUrl,
    required bool isPlaying,
    required bool hasTrack,
    bool isFavorite = false,
  }) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _widgetsChannel.invokeMethod<void>(
        'updateWidgetState',
        <String, Object?>{
          'title': title ?? 'Flute',
          'artist': artist ?? 'Tap to play music',
          'artworkUrl': artworkUrl,
          'isPlaying': isPlaying,
          'hasTrack': hasTrack,
          'isFavorite': isFavorite,
        },
      );
    } catch (_) {}
  }

  /// Registers a dynamic app-icon long-press shortcut for the user's top
  /// pinned playlist alongside static `Search` & `Liked Songs` shortcuts.
  Future<void> updateTopPlaylistShortcut({
    int? playlistId,
    String? playlistName,
  }) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _shortcutNavChannel.invokeMethod<void>(
        'updateDynamicPlaylistShortcut',
        <String, Object?>{
          'playlistId': playlistId,
          'playlistName': playlistName,
        },
      );
    } catch (_) {}
  }

  /// Consumes an initial shortcut target route (`'search'`, `'favorites'`, or
  /// `'playlist:<id>'`) if the app was cold-launched via a launcher shortcut or
  /// Home Screen Widget tap.
  Future<String?> consumeInitialShortcutTarget() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      return await _shortcutNavChannel.invokeMethod<String>(
        'consumePendingShortcut',
      );
    } catch (_) {
      return null;
    }
  }

  /// Listens for hot deep-link route commands emitted when the user taps a
  /// launcher shortcut or Home Screen Widget action while Flute is open.
  void setShortcutNavigationHandler(void Function(String route) onRoute) {
    if (!_isAndroid) {
      return;
    }
    _shortcutNavChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onShortcutRoute' && call.arguments is String) {
        onRoute(call.arguments as String);
      }
    });
  }

  /// Registers handler for widget transport button taps (`play_pause`, `next`, `prev`).
  void setWidgetActionHandler(void Function(String action) onAction) {
    if (!_isAndroid) {
      return;
    }
    _widgetsChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onWidgetAction' && call.arguments is String) {
        onAction(call.arguments as String);
      }
    });
  }

  /// Launches Android's native speech recognition UI (`RecognizerIntent`) and
  /// returns the recognized query phrase, or `null` if cancelled/unavailable.
  Future<String?> promptVoiceSearch({
    String prompt = 'Say a song or artist name',
  }) async {
    if (!_isAndroid) {
      return null;
    }
    try {
      final String? spoken = await _voiceChannel.invokeMethod<String>(
        'startVoiceRecognition',
        <String, Object?>{'prompt': prompt},
      );
      final String trimmed = spoken?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      return null;
    }
  }

  /// Queries whether Android is currently on `wifi`, `cellular`, or `unknown`.
  Future<FluteNetworkTransport> getNetworkTransport() async {
    if (!_isAndroid) {
      return FluteNetworkTransport.unknown;
    }
    try {
      final String? raw = await _deviceChannel.invokeMethod<String>(
        'getNetworkTransport',
      );
      return switch (raw) {
        'wifi' => FluteNetworkTransport.wifi,
        'cellular' => FluteNetworkTransport.cellular,
        _ => FluteNetworkTransport.unknown,
      };
    } catch (_) {
      return FluteNetworkTransport.unknown;
    }
  }

  /// Enables or disables Android `LoudnessEnhancer` attached to [audioSessionId].
  Future<void> setVolumeNormalization({
    required bool enabled,
    int? audioSessionId,
  }) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _deviceChannel.invokeMethod<void>(
        'setLoudnessNormalization',
        <String, Object?>{'enabled': enabled, 'audioSessionId': audioSessionId},
      );
    } catch (_) {}
  }

  /// Returns the current audio output device identifier (e.g.
  /// `'bluetooth:Pixel Buds'`, `'wired'`, or `'speaker'`).
  Future<String?> getActiveAudioDeviceKey() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      return await _deviceChannel.invokeMethod<String>('getActiveAudioDevice');
    } catch (_) {
      return null;
    }
  }

  /// Returns current Android media volume normalized to `0.0..1.0`.
  Future<double?> getSystemMediaVolume() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      return await _deviceChannel.invokeMethod<double>('getMediaVolume');
    } catch (_) {
      return null;
    }
  }

  /// Sets Android media volume cleanly (`0.0..1.0`).
  Future<void> setSystemMediaVolume(double normalized) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _deviceChannel.invokeMethod<void>(
        'setMediaVolume',
        <String, Object?>{'volume': normalized.clamp(0.0, 1.0)},
      );
    } catch (_) {}
  }

  /// Keeps screen awake while Desk / Nightstand Mode is open.
  Future<void> setKeepScreenOn(bool enabled) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _deviceChannel.invokeMethod<void>(
        'setKeepScreenOn',
        <String, Object?>{'enabled': enabled},
      );
    } catch (_) {}
  }

  /// Shares text (e.g., 1-Tap Listen With Friends card) via native Android sheet.
  Future<bool> shareText({required String text, String? subject}) async {
    if (!_isAndroid) {
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    }
    try {
      final bool? ok = await _deviceChannel.invokeMethod<bool>(
        'shareText',
        <String, Object?>{
          'text': text,
          'subject': subject ?? 'Listen on Flute',
        },
      );
      return ok ?? false;
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    }
  }

  /// Shares PNG bytes (e.g., 9:16 Lyric Share Card) via `FileProvider` `ACTION_SEND`.
  Future<bool> shareImageBytes({
    required Uint8List pngBytes,
    String fileName = 'flute_lyric_card.png',
    String? caption,
  }) async {
    if (!_isAndroid) {
      return false;
    }
    try {
      final bool? ok = await _deviceChannel.invokeMethod<bool>(
        'shareImageBytes',
        <String, Object?>{
          'bytes': pngBytes,
          'fileName': fileName,
          'caption': caption ?? '',
        },
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Stream of accelerometer shake detections while subscribed.
  Stream<void> get onShakeDetected {
    if (!_isAndroid) {
      return const Stream<void>.empty();
    }
    return _shakeChannel
        .receiveBroadcastStream()
        .map<void>((_) {})
        .handleError((Object _) {});
  }

  /// Stream of active output device key transitions (e.g. Bluetooth connect/disconnect).
  Stream<String> get onAudioDeviceChanged {
    if (!_isAndroid) {
      return const Stream<String>.empty();
    }
    return _audioDeviceChannel
        .receiveBroadcastStream()
        .where((Object? e) => e is String && e.isNotEmpty)
        .cast<String>()
        .handleError((Object _) {});
  }
}
