import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';

import '../../core/network/network_speed_tracker.dart';
import '../../stream_links/stream_link_models.dart';
import '../online_music_models.dart';
import '../online_music_provider.dart';

/// Isolated provider wrapping Android's native `TeamNewPipe/NewPipeExtractor`
/// (`v0.27.1`) over `MethodChannel("com.flute.app/newpipe")` for fast,
/// multi-service search (YouTube Music, YouTube, SoundCloud, Bandcamp) and
/// direct audio-only stream resolution cached strictly in RAM.
///
/// Falls back cleanly to empty results / unavailable errors in headless Flutter
/// tests or platforms without the native bridge.
class NewPipeMusicProvider implements OnlineMusicProvider {
  /// Creates a [NewPipeMusicProvider].
  NewPipeMusicProvider({
    MethodChannel? channel,
    this.streamCacheTtl = const Duration(minutes: 45),
    DateTime Function()? nowProvider,
  }) : _channel = channel ?? _defaultChannel,
       _nowProvider = nowProvider ?? DateTime.now;

  static const MethodChannel _defaultChannel = MethodChannel(
    'com.flute.app/newpipe',
  );

  static const int _maxCacheEntries = 90;

  final MethodChannel _channel;
  final Duration streamCacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<
    String,
    ({ResolvedAudioStream stream, DateTime expiresAt})
  >
  _streamCache =
      LinkedHashMap<
        String,
        ({ResolvedAudioStream stream, DateTime expiresAt})
      >();

  @override
  String get providerId => OnlineSourceProviders.newpipe;

  @override
  void clearCache() {
    _streamCache.clear();
  }

  /// Searches across [service] (`'ytmusic_songs'`, `'youtube'`, `'soundcloud'`,
  /// `'bandcamp'`) natively via NewPipeExtractor, filtering out `< 30s` clips.
  Future<List<OnlineTrackResult>> searchService(
    String query, {
    String service = 'ytmusic_songs',
    int limit = 15,
  }) async {
    final String clean = query.trim();
    if (clean.isEmpty) {
      return const <OnlineTrackResult>[];
    }
    try {
      final List<dynamic>? rawList = await _channel
          .invokeListMethod<dynamic>('search', <String, Object?>{
            'query': clean,
            'service': service,
            'limit': limit,
          })
          .timeout(const Duration(milliseconds: 3500));
      if (rawList == null || rawList.isEmpty) {
        return const <OnlineTrackResult>[];
      }
      final List<OnlineTrackResult> items = <OnlineTrackResult>[];
      for (final Object? entry in rawList) {
        if (entry is! Map<Object?, Object?>) {
          continue;
        }
        final String url = (entry['url'] as String?)?.trim() ?? '';
        final String title = (entry['title'] as String?)?.trim() ?? '';
        if (url.isEmpty ||
            title.isEmpty ||
            url.toLowerCase().contains('/shorts/')) {
          continue;
        }
        final int? durationMs = (entry['durationMs'] as num?)?.toInt();
        if (durationMs != null && durationMs < 30000) {
          continue;
        }
        final String artist = (entry['artist'] as String?)?.trim() ?? '';
        final String? art = (entry['artworkUrl'] as String?)?.trim();
        items.add(
          OnlineTrackResult(
            providerId: OnlineSourceProviders.newpipe,
            remoteId: 'np_${url.hashCode.toRadixString(16)}',
            title: title,
            artist: artist.isNotEmpty ? artist : null,
            artworkUrl: art != null && art.isNotEmpty ? art : null,
            durationMs: durationMs,
            encryptedMediaUrl: url,
          ),
        );
      }
      return List<OnlineTrackResult>.unmodifiable(items);
    } on MissingPluginException {
      return const <OnlineTrackResult>[];
    } on PlatformException {
      return const <OnlineTrackResult>[];
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    if (page > 1 || query.trim().isEmpty) {
      return OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
    }

    final List<List<OnlineTrackResult>> chunks = await Future.wait(
      <Future<List<OnlineTrackResult>>>[
        searchService(query, service: 'ytmusic_songs', limit: 14),
        searchService(query, service: 'ytmusic_videos', limit: 10),
        searchService(query, service: 'youtube', limit: 12),
        if (sourceFilter == OnlineSearchSourceFilter.all)
          searchService(query, service: 'soundcloud', limit: 8),
        if (sourceFilter == OnlineSearchSourceFilter.all)
          searchService(query, service: 'bandcamp', limit: 6),
      ],
    );

    final Map<String, OnlineTrackResult> deduped =
        <String, OnlineTrackResult>{};
    for (final List<OnlineTrackResult> part in chunks) {
      for (final OnlineTrackResult item in part) {
        deduped.putIfAbsent(item.encryptedMediaUrl, () => item);
      }
    }
    final List<OnlineTrackResult> merged = deduped.values.toList(
      growable: false,
    );
    return OnlineSearchPage(
      items: merged,
      page: 1,
      hasMore: false,
      total: merged.length,
    );
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    final String cleanTarget = streamToken.trim();
    if (cleanTarget.isEmpty) {
      throw const OnlineMusicException(
        'Missing stream identifier for native extraction.',
        code: 'newpipe_empty_target',
      );
    }
    if (retryStep > 2) {
      throw const OnlineMusicException(
        'No lower fallback stream available from native extractor.',
        code: 'online_fallbacks_exhausted',
      );
    }

    final bool preferLow = quality == AudioQualityMode.lowData || retryStep > 0;
    final bool preferUltraLow = retryStep >= 2;
    final String cacheKey =
        '$cleanTarget::${preferUltraLow
            ? 'ultra'
            : preferLow
            ? 'low'
            : 'high'}';
    final DateTime now = _nowProvider().toUtc();
    if (forceRefresh) _streamCache.remove(cacheKey);
    if (!forceRefresh) {
      final cached = _streamCache[cacheKey];
      if (cached != null && now.isBefore(cached.expiresAt)) {
        _streamCache.remove(cacheKey);
        _streamCache[cacheKey] = cached;
        return cached.stream;
      }
      _streamCache.remove(cacheKey);
    }

    final Stopwatch latencyWatch = Stopwatch()..start();
    try {
      final Map<Object?, Object?>? raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'extractAudioStream',
            <String, Object?>{
              'url': cleanTarget,
              'preferLowBitrate': preferLow,
              'preferUltraLowBitrate': preferUltraLow,
            },
          )
          .timeout(const Duration(milliseconds: 3500));
      latencyWatch.stop();
      NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);
      final String? directUrl = (raw?['url'] as String?)?.trim();
      final int? durationMs = (raw?['durationMs'] as num?)?.toInt();
      if (durationMs != null && durationMs < 30000) {
        throw const OnlineMusicException(
          'Skipped <30s preview clip.',
          code: 'preview_clip_rejected',
        );
      }
      if (directUrl == null || directUrl.isEmpty) {
        throw const OnlineMusicException(
          'Native extractor returned no playable audio stream.',
          code: 'newpipe_unavailable',
        );
      }
      final Uri? parsedUri = Uri.tryParse(directUrl);
      if (parsedUri == null ||
          !(parsedUri.scheme == 'http' || parsedUri.scheme == 'https')) {
        throw const OnlineMusicException(
          'Native extractor returned invalid stream URL.',
          code: 'newpipe_invalid_url',
        );
      }
      final ResolvedAudioStream resolved = ResolvedAudioStream(
        streamUri: parsedUri,
        contentType: (raw?['mimeType'] as String?) ?? 'audio/mp4',
        expiresAt: now.add(streamCacheTtl),
      );
      if (_streamCache.length >= _maxCacheEntries) {
        _streamCache.remove(_streamCache.keys.first);
      }
      _streamCache[cacheKey] = (
        stream: resolved,
        expiresAt: now.add(streamCacheTtl),
      );
      return resolved;
    } on OnlineMusicException {
      rethrow;
    } catch (error) {
      throw OnlineMusicException(
        'Native extractor failed: $error',
        code: 'newpipe_error',
      );
    }
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final ResolvedAudioStream stream = await resolvePlayableStream(
      encryptedMediaUrl,
      quality,
      sourceProvider: sourceProvider,
    );
    return <Uri>[stream.streamUri];
  }

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final ResolvedAudioStream stream = await resolvePlayableStream(
      encryptedMediaUrl,
      quality,
      sourceProvider: sourceProvider,
    );
    return stream.streamUri;
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async =>
      throw UnimplementedError();
}
