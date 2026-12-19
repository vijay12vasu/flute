import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers/core_providers.dart';
import '../core/security/secure_storage_service.dart';
import 'playback_providers.dart';
import 'playback_snapshot.dart';

/// Immutable UI state for the Android top-center Floating Island capsule.
@immutable
class FloatingIslandState {
  /// Creates a [FloatingIslandState].
  const FloatingIslandState({
    this.isSupported = false,
    this.isEnabled = false,
    this.hasPermission = false,
    this.isAppForeground = true,
  });

  final bool isSupported;
  final bool isEnabled;
  final bool hasPermission;
  final bool isAppForeground;

  FloatingIslandState copyWith({
    bool? isSupported,
    bool? isEnabled,
    bool? hasPermission,
    bool? isAppForeground,
  }) {
    return FloatingIslandState(
      isSupported: isSupported ?? this.isSupported,
      isEnabled: isEnabled ?? this.isEnabled,
      hasPermission: hasPermission ?? this.hasPermission,
      isAppForeground: isAppForeground ?? this.isAppForeground,
    );
  }
}

/// Platform channel bridge to the native Android top-center
/// `FloatingIslandOverlayService` (`com.flute.app/floating_island`).
class FloatingIslandChannelClient {
  /// Creates a [FloatingIslandChannelClient].
  FloatingIslandChannelClient({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.flute.app/floating_island';

  final MethodChannel _channel;

  void setTransportActionListener(
    Future<void> Function(String action)? onAction,
  ) {
    if (onAction == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onTransportAction' && call.arguments is String) {
        await onAction(call.arguments as String);
      }
    });
  }

  Future<bool> isSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> hasOverlayPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasOverlayPermission') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> requestOverlayPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestOverlayPermission') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setEnabled', <String, Object?>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Safe no-op on non-Android platforms and headless tests.
    } on PlatformException {
      // Safe no-op.
    }
  }

  Future<void> setAppForegroundState(bool foreground) async {
    try {
      await _channel.invokeMethod<void>(
        'setAppForegroundState',
        <String, Object?>{'foreground': foreground},
      );
    } on MissingPluginException {
      // Safe no-op.
    } on PlatformException {
      // Safe no-op.
    }
  }

  Future<void> updatePlaybackState(FlutePlaybackSnapshot snapshot) async {
    try {
      final track = snapshot.currentTrack;
      await _channel.invokeMethod<void>(
        'updatePlaybackState',
        <String, Object?>{
          'hasTrack':
              track != null &&
              snapshot.processingState != FluteProcessingState.idle,
          'isPlaying': snapshot.isPlaying,
          'title': track?.title ?? '',
          'artist': track?.artist ?? '',
          'artworkUrl': track?.artworkUrl,
        },
      );
    } on MissingPluginException {
      // Safe no-op.
    } on PlatformException {
      // Safe no-op.
    }
  }
}

/// Provides the [FloatingIslandChannelClient].
final Provider<FloatingIslandChannelClient> floatingIslandClientProvider =
    Provider<FloatingIslandChannelClient>(
      (Ref ref) => FloatingIslandChannelClient(),
    );

/// Manages persisted toggle state, `SYSTEM_ALERT_WINDOW` permission status,
/// foreground/background auto-hide, and native transport action callbacks for
/// the Vivo/Android Floating Island capsule.
class FloatingIslandController extends Notifier<FloatingIslandState> {
  static const String _prefKey = 'flute_floating_island_enabled';

  FloatingIslandChannelClient get _client =>
      ref.read(floatingIslandClientProvider);
  SecureStorageService get _storage => ref.read(secureStorageServiceProvider);

  @override
  FloatingIslandState build() {
    final FloatingIslandChannelClient client = _client;
    client.setTransportActionListener(_handleNativeTransportAction);
    ref.onDispose(() {
      client.setTransportActionListener(null);
    });
    unawaited(_hydrate());
    return FloatingIslandState(
      isSupported: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
    );
  }

  Future<void> _hydrate() async {
    final bool supported = await _client.isSupported();
    final bool perm = supported ? await _client.hasOverlayPermission() : false;
    final String? saved = await _storage.read(key: _prefKey);
    final bool enabled = (saved == 'true') && supported;
    if (!ref.mounted) {
      return;
    }
    state = state.copyWith(
      isSupported: supported,
      hasPermission: perm,
      isEnabled: enabled,
    );
    await _client.setEnabled(enabled);
    await _client.setAppForegroundState(state.isAppForeground);
  }

  /// Refreshes Android overlay permission state (call after returning from
  /// Android Settings overlay screen).
  Future<void> refreshPermission() async {
    if (!state.isSupported) {
      return;
    }
    final bool perm = await _client.hasOverlayPermission();
    if (!ref.mounted) {
      return;
    }
    state = state.copyWith(hasPermission: perm);
    if (perm && state.isEnabled) {
      await _client.setEnabled(true);
    }
  }

  /// Toggles the background Floating Island capsule ON/OFF. When enabling
  /// without Android overlay permission, requests permission cleanly and keeps
  /// preference saved so it activates as soon as permission is granted.
  Future<bool> setEnabled(bool enabled) async {
    await _storage.write(key: _prefKey, value: enabled ? 'true' : 'false');
    bool hasPerm = state.hasPermission;
    if (enabled && state.isSupported && !hasPerm) {
      hasPerm = await _client.hasOverlayPermission();
      if (!hasPerm) {
        hasPerm = await _client.requestOverlayPermission();
      }
    }
    if (!ref.mounted) {
      return hasPerm;
    }
    state = state.copyWith(isEnabled: enabled, hasPermission: hasPerm);
    await _client.setEnabled(enabled);
    return hasPerm;
  }

  /// Opens Android's overlay permission screen for `com.flute.app`.
  Future<void> requestPermission() async {
    await _client.requestOverlayPermission();
    await refreshPermission();
  }

  /// Syncs foreground/background lifecycle state so the capsule hides inside
  /// Flute and appears only when backgrounded.
  void setAppForeground(bool foreground) {
    if (state.isAppForeground != foreground) {
      state = state.copyWith(isAppForeground: foreground);
    }
    unawaited(_client.setAppForegroundState(foreground));
    if (foreground) {
      unawaited(refreshPermission());
    }
  }

  /// Forwards current playback metadata to the native Floating Island service.
  void syncPlaybackSnapshot(FlutePlaybackSnapshot snapshot) {
    unawaited(_client.updatePlaybackState(snapshot));
  }

  Future<void> _handleNativeTransportAction(String action) async {
    try {
      final PlaybackController playback = ref.read(
        playbackControllerProvider.notifier,
      );
      switch (action) {
        case 'previous':
          await playback.skipToPrevious();
          return;
        case 'playPause':
          await playback.togglePlayPause();
          return;
        case 'next':
          await playback.skipToNext();
          return;
      }
    } catch (_) {
      // Ignore transport callback if handler is unmounted.
    }
  }
}

/// Provides reactive [FloatingIslandState] and controls for Settings & shell.
final NotifierProvider<FloatingIslandController, FloatingIslandState>
floatingIslandControllerProvider =
    NotifierProvider<FloatingIslandController, FloatingIslandState>(
      FloatingIslandController.new,
    );
