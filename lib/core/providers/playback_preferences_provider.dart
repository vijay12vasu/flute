import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../stream_links/stream_link_models.dart';
import '../security/secure_storage_service.dart';
import 'core_providers.dart';

/// Persisted user preferences for smart Wi-Fi / Mobile Data streaming,
/// Crossfade/AutoMix, Skip Silence, Volume Normalization, Private Session,
/// and Per-Device Volume Memory.
@immutable
class PlaybackPreferences {
  /// Creates [PlaybackPreferences].
  const PlaybackPreferences({
    this.smartNetworkQuality = true,
    this.wifiQuality = AudioQualityMode.high,
    this.cellularQuality = AudioQualityMode.lowData,
    this.crossfadeSeconds = 0,
    this.skipSilenceEnabled = false,
    this.smartShuffleEnabled = true,
    this.volumeNormalizationEnabled = false,
    this.volumeLevelingEnabled = false,
    this.privateSessionEnabled = false,
    this.bluetoothAutoResumeEnabled = false,
    this.bluetoothAutoCarModeEnabled = false,
    this.lyricsTranslationLang = 'en',
    this.lastUsedPlaylistId,
    this.deviceVolumes = const <String, double>{},
  });

  final bool smartNetworkQuality;
  final AudioQualityMode wifiQuality;
  final AudioQualityMode cellularQuality;
  final int crossfadeSeconds;
  final bool skipSilenceEnabled;
  final bool smartShuffleEnabled;
  final bool volumeNormalizationEnabled;
  final bool volumeLevelingEnabled;
  final bool privateSessionEnabled;
  final bool bluetoothAutoResumeEnabled;
  final bool bluetoothAutoCarModeEnabled;
  final String lyricsTranslationLang;
  final int? lastUsedPlaylistId;
  final Map<String, double> deviceVolumes;

  PlaybackPreferences copyWith({
    bool? smartNetworkQuality,
    AudioQualityMode? wifiQuality,
    AudioQualityMode? cellularQuality,
    int? crossfadeSeconds,
    bool? skipSilenceEnabled,
    bool? smartShuffleEnabled,
    bool? volumeNormalizationEnabled,
    bool? volumeLevelingEnabled,
    bool? privateSessionEnabled,
    bool? bluetoothAutoResumeEnabled,
    bool? bluetoothAutoCarModeEnabled,
    String? lyricsTranslationLang,
    int? lastUsedPlaylistId,
    Map<String, double>? deviceVolumes,
  }) {
    return PlaybackPreferences(
      smartNetworkQuality: smartNetworkQuality ?? this.smartNetworkQuality,
      wifiQuality: wifiQuality ?? this.wifiQuality,
      cellularQuality: cellularQuality ?? this.cellularQuality,
      crossfadeSeconds: (crossfadeSeconds ?? this.crossfadeSeconds).clamp(0, 6),
      skipSilenceEnabled: skipSilenceEnabled ?? this.skipSilenceEnabled,
      smartShuffleEnabled: smartShuffleEnabled ?? this.smartShuffleEnabled,
      volumeNormalizationEnabled:
          volumeNormalizationEnabled ?? this.volumeNormalizationEnabled,
      volumeLevelingEnabled:
          volumeLevelingEnabled ?? this.volumeLevelingEnabled,
      privateSessionEnabled:
          privateSessionEnabled ?? this.privateSessionEnabled,
      bluetoothAutoResumeEnabled:
          bluetoothAutoResumeEnabled ?? this.bluetoothAutoResumeEnabled,
      bluetoothAutoCarModeEnabled:
          bluetoothAutoCarModeEnabled ?? this.bluetoothAutoCarModeEnabled,
      lyricsTranslationLang:
          lyricsTranslationLang ?? this.lyricsTranslationLang,
      lastUsedPlaylistId: lastUsedPlaylistId ?? this.lastUsedPlaylistId,
      deviceVolumes: deviceVolumes ?? this.deviceVolumes,
    );
  }
}

/// Manages and persists [PlaybackPreferences] cleanly via [SecureStorageService].
class PlaybackPreferencesController extends Notifier<PlaybackPreferences> {
  static const String _storageKey = 'flute_playback_preferences_v1';

  @override
  PlaybackPreferences build() {
    final SecureStorageService storage = ref.watch(
      secureStorageServiceProvider,
    );
    Future<void>.microtask(() async {
      try {
        final String? raw = await storage.read(key: _storageKey);
        if (!ref.mounted || raw == null || raw.trim().isEmpty) {
          return;
        }
        final Object? decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          return;
        }
        final Map<String, double> volumes = <String, double>{};
        final Object? rawVols = decoded['deviceVolumes'];
        if (rawVols is Map<String, dynamic>) {
          for (final MapEntry<String, dynamic> e in rawVols.entries) {
            if (e.value is num) {
              volumes[e.key] = (e.value as num).toDouble().clamp(0.0, 1.0);
            }
          }
        }
        state = PlaybackPreferences(
          smartNetworkQuality:
              (decoded['smartNetworkQuality'] as bool?) ?? true,
          wifiQuality: AudioQualityMode.fromStorageKey(
            decoded['wifiQuality'] as String?,
          ),
          cellularQuality: AudioQualityMode.fromStorageKey(
            decoded['cellularQuality'] as String?,
          ),
          crossfadeSeconds:
              ((decoded['crossfadeSeconds'] as num?)?.toInt() ?? 0).clamp(0, 6),
          skipSilenceEnabled: (decoded['skipSilenceEnabled'] as bool?) ?? false,
          smartShuffleEnabled:
              (decoded['smartShuffleEnabled'] as bool?) ?? true,
          volumeNormalizationEnabled:
              (decoded['volumeNormalizationEnabled'] as bool?) ?? false,
          volumeLevelingEnabled:
              (decoded['volumeLevelingEnabled'] as bool?) ?? false,
          privateSessionEnabled:
              (decoded['privateSessionEnabled'] as bool?) ?? false,
          bluetoothAutoResumeEnabled:
              (decoded['bluetoothAutoResumeEnabled'] as bool?) ?? false,
          bluetoothAutoCarModeEnabled:
              (decoded['bluetoothAutoCarModeEnabled'] as bool?) ?? false,
          lyricsTranslationLang:
              (decoded['lyricsTranslationLang'] as String?) ?? 'en',
          lastUsedPlaylistId: (decoded['lastUsedPlaylistId'] as num?)?.toInt(),
          deviceVolumes: Map<String, double>.unmodifiable(volumes),
        );
      } catch (_) {}
    });
    return const PlaybackPreferences();
  }

  Future<void> _persist(PlaybackPreferences next) async {
    state = next;
    try {
      await ref
          .read(secureStorageServiceProvider)
          .write(
            key: _storageKey,
            value: jsonEncode(<String, Object?>{
              'smartNetworkQuality': next.smartNetworkQuality,
              'wifiQuality': next.wifiQuality.storageKey,
              'cellularQuality': next.cellularQuality.storageKey,
              'crossfadeSeconds': next.crossfadeSeconds,
              'skipSilenceEnabled': next.skipSilenceEnabled,
              'smartShuffleEnabled': next.smartShuffleEnabled,
              'volumeNormalizationEnabled': next.volumeNormalizationEnabled,
              'volumeLevelingEnabled': next.volumeLevelingEnabled,
              'privateSessionEnabled': next.privateSessionEnabled,
              'bluetoothAutoResumeEnabled': next.bluetoothAutoResumeEnabled,
              'bluetoothAutoCarModeEnabled': next.bluetoothAutoCarModeEnabled,
              'lyricsTranslationLang': next.lyricsTranslationLang,
              'lastUsedPlaylistId': next.lastUsedPlaylistId,
              'deviceVolumes': next.deviceVolumes,
            }),
          );
    } catch (_) {}
  }

  Future<void> setSmartNetworkQuality(bool enabled) =>
      _persist(state.copyWith(smartNetworkQuality: enabled));

  Future<void> setWifiQuality(AudioQualityMode mode) =>
      _persist(state.copyWith(wifiQuality: mode));

  Future<void> setCellularQuality(AudioQualityMode mode) =>
      _persist(state.copyWith(cellularQuality: mode));

  Future<void> setCrossfadeSeconds(int seconds) =>
      _persist(state.copyWith(crossfadeSeconds: seconds.clamp(0, 6)));

  Future<void> setSkipSilenceEnabled(bool enabled) =>
      _persist(state.copyWith(skipSilenceEnabled: enabled));

  Future<void> setSmartShuffleEnabled(bool enabled) =>
      _persist(state.copyWith(smartShuffleEnabled: enabled));

  Future<void> setVolumeNormalizationEnabled(bool enabled) =>
      _persist(state.copyWith(volumeNormalizationEnabled: enabled));

  Future<void> setVolumeLevelingEnabled(bool enabled) =>
      _persist(state.copyWith(volumeLevelingEnabled: enabled));

  Future<void> setPrivateSessionEnabled(bool enabled) =>
      _persist(state.copyWith(privateSessionEnabled: enabled));

  Future<void> setBluetoothAutoResumeEnabled(bool enabled) =>
      _persist(state.copyWith(bluetoothAutoResumeEnabled: enabled));

  Future<void> setBluetoothAutoCarModeEnabled(bool enabled) =>
      _persist(state.copyWith(bluetoothAutoCarModeEnabled: enabled));

  Future<void> setLyricsTranslationLang(String langCode) =>
      _persist(state.copyWith(lyricsTranslationLang: langCode));

  Future<void> setLastUsedPlaylistId(int playlistId) =>
      _persist(state.copyWith(lastUsedPlaylistId: playlistId));

  /// Saves the preferred relative volume/gain for [deviceKey] (e.g.
  /// `'bluetooth:Pixel Buds'` or `'speaker'`).
  Future<void> saveDeviceVolume(String deviceKey, double volume) {
    final String cleanKey = deviceKey.trim();
    if (cleanKey.isEmpty) {
      return Future<void>.value();
    }
    final Map<String, double> next = Map<String, double>.of(state.deviceVolumes)
      ..[cleanKey] = volume.clamp(0.0, 1.0);
    return _persist(
      state.copyWith(deviceVolumes: Map<String, double>.unmodifiable(next)),
    );
  }
}

/// Persisted controller for Wi-Fi/Mobile quality, Crossfade, Skip Silence,
/// Normalization, Private Session, and Per-Device Volume Memory.
final NotifierProvider<PlaybackPreferencesController, PlaybackPreferences>
playbackPreferencesProvider =
    NotifierProvider<PlaybackPreferencesController, PlaybackPreferences>(
      PlaybackPreferencesController.new,
    );
