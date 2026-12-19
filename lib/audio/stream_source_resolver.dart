import 'dart:async';
import 'dart:collection';

import '../cloud_providers/cloud_models.dart';
import '../core/database/library_repository.dart';
import '../online_music/online_music_models.dart';
import '../stream_links/stream_link_models.dart';
import 'playable_track.dart';

/// Shared validation rules for resolved playback stream URLs.
abstract final class StreamSourceValidator {
  /// Returns `true` when [uri] points to a known 30-second catalog preview clip
  /// (e.g. JioSaavn/Deezer/iTunes previews) that must never play as a full song.
  static bool isPreviewStreamUri(Uri uri) {
    final String host = uri.host.toLowerCase();
    final String path = uri.path.toLowerCase();
    if (host.contains('preview.saavncdn.com') ||
        host.contains('cdns-preview') ||
        host.contains('audio-ssl.itunes.apple.com')) {
      return true;
    }
    if (path.contains('_preview') || path.contains('/preview/')) {
      return true;
    }
    return false;
  }

  /// Returns `true` when [uri] is a valid playable `http`/`https`/`file` URI.
  static bool isSupportedStreamUri(Uri uri) {
    if (uri.scheme == 'file') {
      return uri.toFilePath().trim().isNotEmpty;
    }
    return (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.trim().isNotEmpty;
  }
}

/// Resolves authenticated cloud or on-demand stream-link audio URIs without
/// coupling the audio engine to SQLite or specific SDKs.
abstract interface class StreamSourceResolver {
  /// Returns a fresh [CloudStreamSource] for [remoteFileId] on [cloudType].
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  });

  /// Resolves a fresh [CloudStreamSource] for [track] regardless of whether it
  /// comes from an isolated cloud folder or an external online catalog/link.
  ///
  /// When [retryStep] > 0 for `'online'` tracks, steps down to lower bitrate
  /// stream candidates automatically.
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  });

  /// Attempts a one-shot cross-provider search (e.g. YouTube <-> JioSaavn)
  /// for an alternate working stream matching [track], or `null` if unavailable.
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track);
}

/// Optional capability for finding alternate sources with original metadata.
abstract interface class VerifiedFallbackStreamResolver {
  /// Returns candidates whose metadata can be checked before loading.
  Future<List<PlayableTrack>> findVerifiedFallbackTracks(PlayableTrack track);
}

/// Optional capability for evicting bad cached stream resolutions immediately.
abstract interface class StreamCacheControlResolver {
  /// Evicts any cached resolved stream for [track].
  void evictTrackStream(PlayableTrack track);
}

/// Default [StreamSourceResolver] backed by [LibraryRepository] with tight
/// per-attempt resolve timeouts, preview URL filtering, and short-TTL caching
/// for verified online streams.
class LibraryStreamSourceResolver
    implements
        StreamSourceResolver,
        VerifiedFallbackStreamResolver,
        StreamCacheControlResolver {
  /// Creates a [LibraryStreamSourceResolver].
  LibraryStreamSourceResolver(
    this._repository, {
    this.onlineResolveTimeout = const Duration(seconds: 6),
    this.fallbackLookupTimeout = const Duration(seconds: 8),
    this.cacheTtl = const Duration(minutes: 3),
    DateTime Function()? nowProvider,
  }) : _nowProvider = nowProvider ?? DateTime.now;

  static const int _maxCacheEntries = 32;

  final LibraryRepository _repository;
  final Duration onlineResolveTimeout;
  final Duration fallbackLookupTimeout;
  final Duration cacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<String, ({CloudStreamSource source, DateTime expiresAt})>
  _resolvedCache =
      LinkedHashMap<
        String,
        ({CloudStreamSource source, DateTime expiresAt})
      >();

  @override
  void evictTrackStream(PlayableTrack track) {
    _resolvedCache.remove(track.playbackKey);
  }

  @override
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) {
    return _repository.resolveStreamSource(
      cloudType: cloudType,
      remoteFileId: remoteFileId,
    );
  }

  @override
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  }) async {
    final String cacheKey = track.playbackKey;
    final bool isOnline =
        track.sourceType == TrackSourceTypes.online ||
        track.sourceType == TrackSourceTypes.youtube;

    if (forceRefresh || retryStep > 0) {
      _resolvedCache.remove(cacheKey);
    } else if (isOnline) {
      final ({CloudStreamSource source, DateTime expiresAt})? cached =
          _resolvedCache[cacheKey];
      if (cached != null) {
        if (_nowProvider().isBefore(cached.expiresAt)) {
          _resolvedCache.remove(cacheKey);
          _resolvedCache[cacheKey] = cached;
          return cached.source;
        }
        _resolvedCache.remove(cacheKey);
      }
    }

    try {
      final Future<CloudStreamSource> future = _repository
          .resolveTrackStreamSource(
            cloudType: track.cloudType,
            remoteFileId: track.remoteFileId,
            sourceType: track.sourceType,
            sourceProvider: track.sourceProvider,
            sourceUrl: track.sourceUrl,
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            forceRefresh: forceRefresh,
            retryStep: retryStep,
          );
      final CloudStreamSource source = isOnline
          ? await future.timeout(onlineResolveTimeout)
          : await future;
      if (isOnline && StreamSourceValidator.isPreviewStreamUri(source.streamUri)) {
        _resolvedCache.remove(cacheKey);
        throw const OnlineMusicException(
          'Rejected 30-second preview stream URL.',
          code: 'preview_clip_rejected',
        );
      }
      if (isOnline && retryStep == 0) {
        _putCache(cacheKey, source);
      }
      return source;
    } catch (_) {
      _resolvedCache.remove(cacheKey);
      rethrow;
    }
  }

  @override
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) {
    return _repository.findCrossProviderFallback(track);
  }

  @override
  Future<List<PlayableTrack>> findVerifiedFallbackTracks(PlayableTrack track) {
    return _repository
        .findVerifiedFallbackTracks(track)
        .timeout(
          fallbackLookupTimeout,
          onTimeout: () => const <PlayableTrack>[],
        );
  }

  void _putCache(String key, CloudStreamSource source) {
    final DateTime now = _nowProvider();
    DateTime expiry = now.add(cacheTtl);
    final DateTime? sourceExpiry = source.expiresAt;
    if (sourceExpiry != null) {
      final DateTime safeExpiry = sourceExpiry.subtract(
        const Duration(seconds: 15),
      );
      if (safeExpiry.isBefore(expiry)) {
        expiry = safeExpiry;
      }
    }
    if (!now.isBefore(expiry)) {
      return;
    }
    _resolvedCache.remove(key);
    while (_resolvedCache.length >= _maxCacheEntries) {
      _resolvedCache.remove(_resolvedCache.keys.first);
    }
    _resolvedCache[key] = (source: source, expiresAt: expiry);
  }
}
