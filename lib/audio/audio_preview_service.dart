import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import '../cloud_providers/cloud_models.dart';
import '../core/database/app_database.dart';
import '../core/providers/app_providers.dart';
import '../online_music/online_music_models.dart';
import '../stream_links/stream_link_models.dart';
import 'playable_track.dart';
import 'playback_providers.dart';

/// Lightweight independent preview player for **Hold-to-Peek 10-Second Preview**
/// across Search, Home, and Playlists without wiping the active queue.
class AudioPreviewService {
  /// Creates an [AudioPreviewService].
  AudioPreviewService({required this._ref, AudioPlayer? previewPlayer})
    : _customPlayer = previewPlayer;

  /// Maximum duration of a single Hold-to-Peek preview clip.
  static const Duration maxPreviewDuration = Duration(seconds: 10);

  final Ref _ref;
  final AudioPlayer? _customPlayer;
  AudioPlayer? _ownedPlayer;
  int _previewToken = 0;
  bool _isPreviewing = false;
  Timer? _autoStopTimer;

  AudioPlayer _ensurePlayer() {
    return _customPlayer ?? (_ownedPlayer ??= AudioPlayer());
  }

  /// Starts streaming a 10-second preview of [track] while softly ducking
  /// active main playback volume (`0.18`).
  Future<void> startPreview(OnlineTrackResult track) async {
    await _runPreviewStream(
      resolveUri: () async {
        final AudioQualityMode quality = _ref.read(audioQualityModeProvider);
        final ResolvedAudioStream stream = await _ref
            .read(onlineMusicProvider)
            .resolvePlayableStream(
              track.encryptedMediaUrl,
              quality,
              sourceProvider: track.providerId,
            );
        return (uri: stream.streamUri, headers: stream.headers);
      },
    );
  }

  /// Starts streaming a 10-second preview of any [PlayableTrack] (used by Home
  /// and Playlist rows).
  Future<void> startPreviewPlayable(PlayableTrack track) async {
    await _runPreviewStream(
      resolveUri: () async {
        final CloudStreamSource resolved = await _ref
            .read(streamSourceResolverProvider)
            .resolveTrackStream(track);
        return (uri: resolved.streamUri, headers: resolved.headers);
      },
    );
  }

  /// Convenience wrapper starting a 10-second preview for a Drift [Track].
  Future<void> startPreviewDrift(Track track) {
    return startPreviewPlayable(PlayableTrack.fromTrack(track));
  }

  Future<void> _runPreviewStream({
    required Future<({Uri uri, Map<String, String> headers})> Function()
    resolveUri,
  }) async {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    final int token = ++_previewToken;
    _isPreviewing = true;

    final handler = _ref.read(audioHandlerProvider);
    try {
      await handler.setDuckingVolume(0.18);
      final resolved = await resolveUri();
      if (token != _previewToken || !_isPreviewing) {
        return;
      }
      final AudioPlayer player = _ensurePlayer();
      await player.setAudioSource(
        AudioSource.uri(resolved.uri, headers: resolved.headers),
        initialPosition: const Duration(seconds: 25),
      );
      if (token != _previewToken || !_isPreviewing) {
        return;
      }
      await player.setVolume(0.92);
      unawaited(player.play());
      _autoStopTimer = Timer(maxPreviewDuration, () {
        if (token == _previewToken && _isPreviewing) {
          unawaited(stopPreview());
        }
      });
    } catch (_) {
      // Preview failures fail quietly so holding never interrupts active playback.
    } finally {
      if (token == _previewToken && _isPreviewing && _autoStopTimer == null) {
        await stopPreview();
      }
    }
  }

  /// Stops any active preview immediately and smoothly restores main playback
  /// volume to `1.0`.
  Future<void> stopPreview() async {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _previewToken += 1;
    final bool shouldRestoreVolume = _isPreviewing || _previewToken > 0;
    _isPreviewing = false;
    try {
      final AudioPlayer? player = _customPlayer ?? _ownedPlayer;
      if (player != null) {
        await player.stop();
      }
    } catch (_) {}

    if (shouldRestoreVolume) {
      try {
        await _ref.read(audioHandlerProvider).setDuckingVolume(1.0);
      } catch (_) {}
    }
  }

  /// Releases the standalone preview player resources.
  Future<void> dispose() async {
    await stopPreview();
    try {
      _ref.read(audioHandlerProvider).setPreviewStopCallback(null);
    } catch (_) {}
    await _ownedPlayer?.dispose();
    _ownedPlayer = null;
  }
}

/// Provides the app-wide [AudioPreviewService] for long-press previews.
final Provider<AudioPreviewService> audioPreviewServiceProvider =
    Provider<AudioPreviewService>((Ref ref) {
      final AudioPreviewService service = AudioPreviewService(ref: ref);
      ref
          .read(audioHandlerProvider)
          .setPreviewStopCallback(service.stopPreview);
      ref.onDispose(service.dispose);
      return service;
    });
