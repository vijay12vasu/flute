import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/network/network_speed_tracker.dart';
import '../../stream_links/stream_link_models.dart';
import '../online_music_models.dart';
import '../online_music_provider.dart';
import '../shared_http_client.dart';
import '../../core/utils/background_json.dart';
import 'des_ecb.dart';
import 'html_entity_decoder.dart';

/// Optional async verifier that returns whether a mapped candidate URL is
/// reachable (e.g. via a fast `HEAD` or `Range: bytes=0-0` probe).
typedef OnlineUrlReachableCheck = Future<bool> Function(Uri candidateUri);

class _ParsedSongPage {
  const _ParsedSongPage({
    required this.items,
    required this.total,
    required this.rawResultCount,
  });

  final List<OnlineTrackResult> items;
  final int total;
  final int rawResultCount;
}

class _CachedSearchEntry {
  const _CachedSearchEntry({required this.page, required this.expiresAt});

  final OnlineSearchPage page;
  final DateTime expiresAt;
}

class _CachedStreamEntry {
  const _CachedStreamEntry({required this.candidates, required this.expiresAt});

  final List<Uri> candidates;
  final DateTime expiresAt;
}

class _AlbumMatch {
  const _AlbumMatch({required this.albumId, this.albumTitle});

  final String albumId;
  final String? albumTitle;
}

/// JioSaavn implementation of [OnlineMusicProvider] for full-song search
/// (`api_version=4` + legacy fallback, Page-1 movie/album expansion) and
/// DES-ECB decrypted streaming with zero local audio file storage.
///
/// Strictly isolated inside `lib/online_music/jiosaavn/`.
class JioSaavnMusicProvider implements OnlineMusicProvider {
  /// Creates a [JioSaavnMusicProvider].
  JioSaavnMusicProvider({
    http.Client Function()? httpClientFactory,
    this._urlReachableCheck,
    this.searchCacheTtl = const Duration(minutes: 10),
    this.streamCacheTtl = const Duration(minutes: 45),
    DateTime Function()? nowProvider,
  }) : _customHttpClientFactory = httpClientFactory,
       _nowProvider = nowProvider ?? DateTime.now;

  /// Canonical provider key (`'jiosaavn'`).
  static const String jioSaavnProviderId = 'jiosaavn';

  static const int _maxSearchCacheEntries = 30;
  static const int _maxStreamCacheEntries = 80;

  static const Map<String, String> _requestHeaders = <String, String>{
    'Accept': 'application/json',
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
  };

  static final RegExp _bitrateSuffixPattern = RegExp(
    r'_(48|96|160|320)(\.[a-z0-9]+)$',
    caseSensitive: false,
  );

  final http.Client Function()? _customHttpClientFactory;
  final OnlineUrlReachableCheck? _urlReachableCheck;
  final Duration searchCacheTtl;
  final Duration streamCacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<String, _CachedSearchEntry> _searchCache =
      LinkedHashMap<String, _CachedSearchEntry>();
  final LinkedHashMap<String, _CachedStreamEntry> _streamCache =
      LinkedHashMap<String, _CachedStreamEntry>();

  @override
  String get providerId => jioSaavnProviderId;

  http.Client _acquireClient() => SharedHttpClientPool.instance.acquire(
    customFactory: _customHttpClientFactory,
  );

  void _releaseClient(http.Client client) => SharedHttpClientPool.instance
      .release(client, customFactory: _customHttpClientFactory);

  @override
  void clearCache() {
    _searchCache.clear();
    _streamCache.clear();
  }

  /// Closes caches cleanly.
  void close() {
    clearCache();
  }

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    final String trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      return OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
    }

    final DateTime now = _nowProvider();
    final String cacheKey = '${trimmedQuery.toLowerCase()}|$page|$limit';
    final _CachedSearchEntry? cached = _searchCache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        // Move to most-recently-used position cleanly.
        _searchCache.remove(cacheKey);
        _searchCache[cacheKey] = cached;
        return cached.page;
      }
      _searchCache.remove(cacheKey);
    }

    final http.Client client = _acquireClient();
    final Stopwatch latencyWatch = Stopwatch()..start();
    try {
      final Future<_ParsedSongPage> songPageFuture = _searchSongsWithFallback(
        client,
        query: trimmedQuery,
        page: page,
        limit: limit,
      );
      final Future<List<OnlineTrackResult>> albumExpansionFuture = page == 1
          ? _fetchTopAlbumExpansionTracks(client, query: trimmedQuery)
                .timeout(
                  const Duration(milliseconds: 1500),
                  onTimeout: () => const <OnlineTrackResult>[],
                )
          : Future<List<OnlineTrackResult>>.value(const <OnlineTrackResult>[]);

      final _ParsedSongPage songPage = await songPageFuture;
      final List<OnlineTrackResult> albumTracks = await albumExpansionFuture;
      latencyWatch.stop();
      NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);

      final Map<String, OnlineTrackResult> mergedById =
          <String, OnlineTrackResult>{};
      for (final OnlineTrackResult item in songPage.items) {
        mergedById.putIfAbsent(item.remoteId, () => item);
      }
      for (final OnlineTrackResult item in albumTracks) {
        mergedById.putIfAbsent(item.remoteId, () => item);
      }

      // Prefer tracks with an explicit artist/author name while keeping relative order.
      final List<OnlineTrackResult> withArtist = <OnlineTrackResult>[];
      final List<OnlineTrackResult> withoutArtist = <OnlineTrackResult>[];
      for (final OnlineTrackResult item in mergedById.values) {
        if (item.artist != null && item.artist!.trim().isNotEmpty) {
          withArtist.add(item);
        } else {
          withoutArtist.add(item);
        }
      }

      final List<OnlineTrackResult> merged =
          List<OnlineTrackResult>.unmodifiable(<OnlineTrackResult>[
            ...withArtist,
            ...withoutArtist,
          ]);
      final int effectiveTotal = songPage.total > merged.length
          ? songPage.total
          : merged.length;
      final bool hasMore =
          (songPage.total > page * limit) || (songPage.rawResultCount >= limit);

      final OnlineSearchPage resultPage = OnlineSearchPage(
        items: merged,
        page: page,
        hasMore: hasMore,
        total: effectiveTotal,
      );

      if (_searchCache.length >= _maxSearchCacheEntries) {
        _searchCache.remove(_searchCache.keys.first);
      }
      _searchCache[cacheKey] = _CachedSearchEntry(
        page: resultPage,
        expiresAt: _nowProvider().add(searchCacheTtl),
      );
      return resultPage;
    } on TimeoutException {
      throw const OnlineMusicException(
        'Search timed out. Check your internet connection and try again.',
        code: 'jiosaavn_timeout',
        isNetworkError: true,
      );
    } on SocketException {
      throw const OnlineMusicException(
        'No internet connection — Online Search requires network access.',
        code: 'jiosaavn_offline',
        isNetworkError: true,
      );
    } on http.ClientException catch (error) {
      throw OnlineMusicException(
        'Network error during search: ${error.message}',
        code: 'jiosaavn_client_error',
        isNetworkError: true,
      );
    } finally {
      _releaseClient(client);
    }
  }

  Future<_ParsedSongPage> _searchSongsWithFallback(
    http.Client client, {
    required String query,
    required int page,
    required int limit,
  }) async {
    final Uri v4Uri = Uri.https(
      'www.jiosaavn.com',
      '/api.php',
      <String, String>{
        '__call': 'search.getResults',
        '_format': 'json',
        '_marker': '0',
        'api_version': '4',
        'ctx': 'web6dot0',
        'q': query,
        'p': '$page',
        'n': '$limit',
      },
    );

    OnlineMusicException? v4Failure;
    try {
      final _ParsedSongPage v4Page = await _executeSongSearchUri(client, v4Uri);
      if (v4Page.items.isNotEmpty) {
        return v4Page;
      }
    } on TimeoutException {
      v4Failure = const OnlineMusicException(
        'Primary search endpoint timed out.',
        code: 'jiosaavn_primary_timeout',
        isNetworkError: true,
      );
      try {
        final Uri mirrorUri = v4Uri.replace(host: 'jiosaavn.com');
        final _ParsedSongPage mirrorPage = await _executeSongSearchUri(
          client,
          mirrorUri,
        );
        if (mirrorPage.items.isNotEmpty) return mirrorPage;
      } catch (_) {}
    } on OnlineMusicException catch (error) {
      v4Failure = error;
      if (error.isNetworkError) {
        // Attempt secondary mirror before surfacing a network error.
        try {
          final Uri mirrorUri = v4Uri.replace(host: 'jiosaavn.com');
          final _ParsedSongPage mirrorPage = await _executeSongSearchUri(
            client,
            mirrorUri,
          );
          if (mirrorPage.items.isNotEmpty) {
            return mirrorPage;
          }
        } catch (_) {}
        rethrow;
      }
    }

    // Fallback to legacy non-v4 endpoint when v4 returns empty results or
    // an HTTP/JSON error.
    final Uri legacyUri = Uri.https(
      'www.jiosaavn.com',
      '/api.php',
      <String, String>{
        '__call': 'search.getResults',
        '_format': 'json',
        '_marker': '0',
        'cc': 'in',
        'includeMetaTags': '1',
        'q': query,
        'p': '$page',
        'n': '$limit',
      },
    );

    try {
      return await _executeSongSearchUri(client, legacyUri);
    } on OnlineMusicException catch (legacyError) {
      if (legacyError.isNetworkError) {
        try {
          return await _executeSongSearchUri(
            client,
            legacyUri.replace(host: 'jiosaavn.com'),
          );
        } catch (_) {}
      }
      if (legacyError.isNetworkError || v4Failure == null) {
        rethrow;
      }
      throw v4Failure;
    }
  }

  Future<_ParsedSongPage> _executeSongSearchUri(
    http.Client client,
    Uri requestUri,
  ) async {
    final http.Response response = await client
        .get(requestUri, headers: _requestHeaders)
        .timeout(const Duration(milliseconds: 1800));

    if (response.statusCode != 200) {
      throw OnlineMusicException(
        'Online search failed (HTTP ${response.statusCode}).',
        code: 'jiosaavn_http_${response.statusCode}',
        isNetworkError: response.statusCode >= 500,
      );
    }

    final Object? decoded;
    try {
      decoded = await decodeJsonPayload(response.body);
    } on FormatException {
      throw const OnlineMusicException(
        'Could not read search response.',
        code: 'jiosaavn_invalid_json',
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw const OnlineMusicException(
        'Unexpected response from online music catalog.',
        code: 'jiosaavn_invalid_json',
      );
    }

    final int total = _parseInt(decoded['total']) ?? 0;
    final Object? rawResults = decoded['results'];
    if (rawResults is! List<dynamic>) {
      return _ParsedSongPage(
        items: const <OnlineTrackResult>[],
        total: total,
        rawResultCount: 0,
      );
    }

    final List<OnlineTrackResult> tracks = <OnlineTrackResult>[];
    for (final Map<String, dynamic> item
        in rawResults.whereType<Map<String, dynamic>>()) {
      final OnlineTrackResult? parsed = _parseSongItem(item);
      if (parsed != null) {
        tracks.add(parsed);
      }
    }

    return _ParsedSongPage(
      items: List<OnlineTrackResult>.unmodifiable(tracks),
      total: total,
      rawResultCount: rawResults.length,
    );
  }

  /// Queries top 2 matching albums/movies on `page == 1` and fetches their
  /// tracklists so searching a movie name immediately returns all soundtrack songs.
  ///
  /// Fails open on any error so album lookup never disrupts song search.
  Future<List<OnlineTrackResult>> _fetchTopAlbumExpansionTracks(
    http.Client client, {
    required String query,
  }) async {
    try {
      final Uri albumSearchUri = Uri.https(
        'www.jiosaavn.com',
        '/api.php',
        <String, String>{
          '__call': 'search.getAlbumResults',
          '_format': 'json',
          '_marker': '0',
          'api_version': '4',
          'ctx': 'web6dot0',
          'cc': 'in',
          'q': query,
          'p': '1',
          'n': '2',
        },
      );

      final http.Response response = await client
          .get(albumSearchUri, headers: _requestHeaders)
          .timeout(const Duration(milliseconds: 1000));
      if (response.statusCode != 200) {
        return const <OnlineTrackResult>[];
      }

      final Object? decoded = await decodeJsonPayload(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const <OnlineTrackResult>[];
      }

      final Object? rawAlbums = decoded['results'];
      if (rawAlbums is! List<dynamic>) {
        return const <OnlineTrackResult>[];
      }

      final List<_AlbumMatch> matchedAlbums = <_AlbumMatch>[];
      for (final Map<String, dynamic> item
          in rawAlbums.whereType<Map<String, dynamic>>()) {
        final String? id =
            ((item['id'] as String?) ?? (item['albumid'] as String?))?.trim();
        if (id == null || id.isEmpty) {
          continue;
        }
        final String rawName =
            (item['title'] as String?) ?? (item['name'] as String?) ?? '';
        final String cleanAlbum = decodeHtmlEntities(rawName);
        matchedAlbums.add(
          _AlbumMatch(
            albumId: id,
            albumTitle: cleanAlbum.isEmpty ? null : cleanAlbum,
          ),
        );
        if (matchedAlbums.length >= 2) {
          break;
        }
      }

      if (matchedAlbums.isEmpty) {
        return const <OnlineTrackResult>[];
      }

      final List<List<OnlineTrackResult>> perAlbum = await Future.wait(
        matchedAlbums.map(
          (_AlbumMatch album) => _fetchAlbumTracks(client, album),
        ),
      );

      final List<OnlineTrackResult> combined = <OnlineTrackResult>[];
      for (final List<OnlineTrackResult> songs in perAlbum) {
        combined.addAll(songs);
      }
      return combined;
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  Future<List<OnlineTrackResult>> _fetchAlbumTracks(
    http.Client client,
    _AlbumMatch album,
  ) async {
    try {
      final Uri detailUri = Uri.https(
        'www.jiosaavn.com',
        '/api.php',
        <String, String>{
          '__call': 'content.getAlbumDetails',
          '_format': 'json',
          '_marker': '0',
          'api_version': '4',
          'ctx': 'web6dot0',
          'cc': 'in',
          'albumid': album.albumId,
        },
      );

      final http.Response response = await client
          .get(detailUri, headers: _requestHeaders)
          .timeout(const Duration(milliseconds: 1100));
      if (response.statusCode != 200) {
        return const <OnlineTrackResult>[];
      }

      final Object? decoded = await decodeJsonPayload(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const <OnlineTrackResult>[];
      }

      final String detailAlbumTitle = decodeHtmlEntities(
        (decoded['title'] as String?) ??
            (decoded['name'] as String?) ??
            album.albumTitle ??
            '',
      );
      final Object? rawList = decoded['list'] ?? decoded['songs'];
      if (rawList is! List<dynamic>) {
        return const <OnlineTrackResult>[];
      }

      final List<OnlineTrackResult> tracks = <OnlineTrackResult>[];
      for (final Map<String, dynamic> item
          in rawList.whereType<Map<String, dynamic>>()) {
        final OnlineTrackResult? parsed = _parseSongItem(
          item,
          fallbackAlbum: detailAlbumTitle.isEmpty ? null : detailAlbumTitle,
        );
        if (parsed != null) {
          tracks.add(parsed);
        }
      }
      return tracks;
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final DateTime now = _nowProvider();
    final String cacheKey = '$encryptedMediaUrl|${quality.storageKey}';
    final _CachedStreamEntry? cached = _streamCache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        return cached.candidates;
      }
      _streamCache.remove(cacheKey);
    }

    final String decryptedRaw;
    try {
      decryptedRaw = decryptJioSaavnMediaUrl(encryptedMediaUrl);
    } on FormatException catch (error) {
      throw OnlineMusicException(
        'Invalid audio stream descriptor: ${error.message}',
        code: 'jiosaavn_decrypt_failed',
      );
    }

    if (decryptedRaw.contains('preview.saavncdn.com') ||
        decryptedRaw.contains('_preview')) {
      throw const OnlineMusicException(
        'Refused 30-second preview stream.',
        code: 'jiosaavn_preview_rejected',
      );
    }

    final Uri? parsedBase = Uri.tryParse(decryptedRaw);
    if (parsedBase == null ||
        parsedBase.host.trim().isEmpty ||
        (parsedBase.scheme != 'https' && parsedBase.scheme != 'http')) {
      throw const OnlineMusicException(
        'Decrypted stream URL is malformed.',
        code: 'jiosaavn_malformed_url',
      );
    }

    final Uri httpsBase = parsedBase.scheme == 'http'
        ? parsedBase.replace(scheme: 'https')
        : parsedBase;

    final List<Uri> candidates = candidateUrisForQuality(httpsBase, quality);
    if (_streamCache.length >= _maxStreamCacheEntries) {
      _streamCache.remove(_streamCache.keys.first);
    }
    _streamCache[cacheKey] = _CachedStreamEntry(
      candidates: candidates,
      expiresAt: now.add(streamCacheTtl),
    );
    return candidates;
  }

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final Stopwatch latencyWatch = Stopwatch()..start();
    final List<Uri> candidates = await resolveAudioCandidates(
      encryptedMediaUrl,
      quality,
      sourceProvider: sourceProvider,
    );
    if (candidates.length <= 1 ||
        _urlReachableCheck == null ||
        (quality == AudioQualityMode.balanced &&
            _urlReachableCheck == defaultUrlReachableCheck)) {
      latencyWatch.stop();
      NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);
      return candidates.first;
    }

    for (final Uri candidate in candidates) {
      try {
        if (await _urlReachableCheck(candidate)) {
          latencyWatch.stop();
          NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);
          return candidate;
        }
      } catch (_) {
        // Fall through to lower bitrate candidate.
      }
    }
    latencyWatch.stop();
    NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);
    return candidates.last;
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      _streamCache.remove('$streamToken|${quality.storageKey}');
    }
    if (retryStep <= 0) {
      final Uri uri = await resolveAudioStream(
        streamToken,
        quality,
        sourceProvider: sourceProvider,
      );
      return ResolvedAudioStream(streamUri: uri, contentType: 'audio/mp4');
    }
    final List<Uri> candidates = await resolveAudioCandidates(
      streamToken,
      quality,
      sourceProvider: sourceProvider,
    );
    if (retryStep >= candidates.length) {
      throw const OnlineMusicException(
        'No lower bitrate fallbacks remaining for this track.',
        code: 'online_fallbacks_exhausted',
      );
    }
    return ResolvedAudioStream(
      streamUri: candidates[retryStep],
      contentType: 'audio/mp4',
    );
  }

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async {
    final OnlineSearchPage page = await searchSongs(seed.title, limit: 15);
    return page.items
        .where((OnlineTrackResult candidate) {
          if (candidate.remoteId == seed.remoteId &&
              candidate.providerId == seed.providerId) {
            return false;
          }
          if (seed.durationMs != null && candidate.durationMs != null) {
            final int diff = (seed.durationMs! - candidate.durationMs!).abs();
            return diff <= durationTolerance.inMilliseconds;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) {
    throw const OnlineMusicException(
      'Direct link resolution requires the multi-source aggregator.',
      code: 'unsupported_pasted_link',
    );
  }

  /// Ordered bitrate candidate URLs for [quality] (supporting automatic
  /// runtime step-down on failure):
  /// - `lowData` -> `_48.mp4`, `_96.mp4`
  /// - `balanced` -> `_96.mp4`, `_48.mp4`
  /// - `high` -> `_320.mp4`, `_160.mp4`, `_96.mp4`, `_48.mp4`
  @visibleForTesting
  static List<Uri> candidateUrisForQuality(
    Uri decryptedHttpsUri,
    AudioQualityMode quality,
  ) {
    final List<String> targets = switch (quality) {
      AudioQualityMode.lowData => <String>['48', '96'],
      AudioQualityMode.balanced => <String>['96', '48'],
      AudioQualityMode.high => <String>['320', '160', '96', '48'],
    };

    final List<Uri> uris = <Uri>[];
    for (final String kbps in targets) {
      final Uri mapped = _replaceBitrateSuffix(decryptedHttpsUri, kbps);
      if (!uris.contains(mapped)) {
        uris.add(mapped);
      }
    }
    return List<Uri>.unmodifiable(uris);
  }

  /// Lightweight `HEAD` probe returning `false` only when the CDN explicitly
  /// reports 403/404 so missing `_48.mp4` or `_320.mp4` bitrates fall back cleanly.
  static Future<bool> defaultUrlReachableCheck(Uri candidateUri) async {
    final http.Client client = SharedHttpClientPool.instance.acquire();
    try {
      final http.Request req = http.Request('HEAD', candidateUri);
      final http.StreamedResponse res = await client
          .send(req)
          .timeout(const Duration(seconds: 3));
      await res.stream.drain<void>();
      return res.statusCode != 404 && res.statusCode != 403;
    } catch (_) {
      return true;
    } finally {
      SharedHttpClientPool.instance.release(client);
    }
  }

  static Uri _replaceBitrateSuffix(Uri uri, String kbps) {
    final String path = uri.path;
    final Match? match = _bitrateSuffixPattern.firstMatch(path);
    if (match == null) {
      return uri;
    }
    final String updatedPath = path.replaceFirst(
      _bitrateSuffixPattern,
      '_$kbps${match.group(2)!}',
    );
    return uri.replace(path: updatedPath);
  }

  OnlineTrackResult? _parseSongItem(
    Map<String, dynamic> item, {
    String? fallbackAlbum,
  }) {
    final Map<String, dynamic>? moreInfo =
        item['more_info'] is Map<String, dynamic>
        ? item['more_info'] as Map<String, dynamic>
        : null;

    final String rawType = ((item['type'] as String?) ?? '')
        .trim()
        .toLowerCase();
    if (rawType.isNotEmpty && rawType != 'song') {
      return null;
    }

    final String rawId = (item['id'] as String?)?.trim() ?? '';
    final String rawTitle =
        (item['title'] as String?) ?? (item['song'] as String?) ?? '';
    final String cleanTitle = decodeHtmlEntities(rawTitle);

    // Dual-shape: support both v4 `more_info.encrypted_media_url` and legacy
    // top-level `encrypted_media_url`; never use 30s `media_preview_url`.
    final String encryptedMediaUrl =
        ((moreInfo?['encrypted_media_url'] as String?) ??
                (item['encrypted_media_url'] as String?) ??
                '')
            .trim();

    if (rawId.isEmpty || cleanTitle.isEmpty || encryptedMediaUrl.isEmpty) {
      return null;
    }

    final int? seconds = _parseInt(moreInfo?['duration'] ?? item['duration']);
    // Keep full-length tracks only: drop short (< 30s) clips.
    if (seconds != null && seconds < 30) {
      return null;
    }
    final int? durationMs = seconds != null && seconds > 0
        ? seconds * 1000
        : null;

    final Object? raw320 = moreInfo?['320kbps'] ?? item['320kbps'];
    final bool supports320 =
        raw320 == true ||
        (raw320 is String && raw320.trim().toLowerCase() == 'true');

    final String rawAlbum =
        (moreInfo?['album'] as String?) ??
        (item['album'] as String?) ??
        fallbackAlbum ??
        '';
    final String cleanAlbum = decodeHtmlEntities(rawAlbum);
    final String? cleanArtist = _extractArtist(item, moreInfo);
    final String? artworkUrl = _normalizeArtworkUrl(
      (moreInfo?['image'] as String?) ?? (item['image'] as String?),
    );
    final String rawLanguage =
        ((moreInfo?['language'] as String?) ??
                (item['language'] as String?) ??
                '')
            .trim();
    final int? playCount = _parseInt(
      item['play_count'] ??
          moreInfo?['play_count'] ??
          item['playCount'] ??
          moreInfo?['playCount'],
    );

    return OnlineTrackResult(
      providerId: providerId,
      remoteId: rawId,
      title: cleanTitle,
      encryptedMediaUrl: encryptedMediaUrl,
      durationMs: durationMs,
      supports320kbps: supports320,
      artist: cleanArtist,
      album: cleanAlbum.isEmpty ? null : cleanAlbum,
      artworkUrl: artworkUrl,
      popularityRank: playCount,
      language: rawLanguage.isEmpty ? null : rawLanguage.toLowerCase(),
    );
  }

  static final RegExp _imageSizePattern = RegExp(
    r'-(50x50|150x150)(\.[a-z0-9]+)$',
    caseSensitive: false,
  );

  String? _normalizeArtworkUrl(String? rawUrl) {
    final String trimmed = rawUrl?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }
    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        parsed.host.trim().isEmpty ||
        (parsed.scheme != 'https' && parsed.scheme != 'http')) {
      return null;
    }
    final Uri httpsUri = parsed.scheme == 'http'
        ? parsed.replace(scheme: 'https')
        : parsed;
    final String upgradedPath = httpsUri.path.replaceFirstMapped(
      _imageSizePattern,
      (Match m) => '-500x500${m.group(2)!}',
    );
    return httpsUri.replace(path: upgradedPath).toString();
  }

  String? _extractArtist(
    Map<String, dynamic> item,
    Map<String, dynamic>? moreInfo,
  ) {
    final Object? artistMapRaw = moreInfo?['artistMap'];
    if (artistMapRaw is Map<String, dynamic>) {
      final String? fromPrimary = _joinArtistNames(
        artistMapRaw['primary_artists'],
      );
      if (fromPrimary != null) {
        return fromPrimary;
      }
      final String? fromAll = _joinArtistNames(artistMapRaw['artists']);
      if (fromAll != null) {
        return fromAll;
      }
    }

    final List<String?> candidates = <String?>[
      moreInfo?['music'] as String?,
      item['music'] as String?,
      item['primary_artists'] as String?,
      moreInfo?['singers'] as String?,
      item['singers'] as String?,
      item['subtitle'] as String?,
    ];
    for (final String? raw in candidates) {
      if (raw == null || raw.trim().isEmpty) {
        continue;
      }
      final String decoded = decodeHtmlEntities(raw);
      if (decoded.isNotEmpty) {
        return decoded;
      }
    }
    return null;
  }

  String? _joinArtistNames(Object? rawList) {
    if (rawList is! List<dynamic>) {
      return null;
    }
    final List<String> names = <String>[];
    final Set<String> seen = <String>{};
    for (final Map<String, dynamic> entry
        in rawList.whereType<Map<String, dynamic>>()) {
      final String rawName = (entry['name'] as String?) ?? '';
      final String decoded = decodeHtmlEntities(rawName);
      if (decoded.isEmpty) {
        continue;
      }
      if (seen.add(decoded.toLowerCase())) {
        names.add(decoded);
      }
    }
    if (names.isEmpty) {
      return null;
    }
    return names.join(', ');
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async {
    final String trimmed = query.trim();
    if (trimmed.length < 2) {
      return const <String>[];
    }

    final http.Client client = _acquireClient();
    try {
      final Uri uri = Uri.https(
        'www.jiosaavn.com',
        '/api.php',
        <String, String>{
          '__call': 'autocomplete.get',
          '_format': 'json',
          '_marker': '0',
          'cc': 'in',
          'includeMetaTags': '1',
          'query': trimmed,
        },
      );
      final http.Response response = await client
          .get(uri, headers: _requestHeaders)
          .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) {
        return const <String>[];
      }

      final Object? decoded = await decodeJsonPayload(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const <String>[];
      }

      final List<String> suggestions = <String>[];
      final Set<String> seen = <String>{};

      void extractFromSection(Object? section) {
        if (section is! Map<String, dynamic>) {
          return;
        }
        final Object? data = section['data'];
        if (data is! List<dynamic>) {
          return;
        }
        for (final Map<String, dynamic> entry
            in data.whereType<Map<String, dynamic>>()) {
          final String raw =
              (entry['title'] as String?) ?? (entry['name'] as String?) ?? '';
          final String clean = decodeHtmlEntities(raw).trim();
          if (clean.isEmpty) {
            continue;
          }
          if (seen.add(clean.toLowerCase())) {
            suggestions.add(clean);
            if (suggestions.length >= 8) {
              return;
            }
          }
        }
      }

      extractFromSection(decoded['songs']);
      if (suggestions.length < 8) {
        extractFromSection(decoded['albums']);
      }
      if (suggestions.length < 8) {
        extractFromSection(decoded['topquery']);
      }
      return List<String>.unmodifiable(suggestions);
    } catch (_) {
      return const <String>[];
    } finally {
      _releaseClient(client);
    }
  }

  int? _parseInt(Object? raw) {
    return switch (raw) {
      final num n => n.toInt(),
      final String s => int.tryParse(s.replaceAll(RegExp(r'[,\s]'), '').trim()),
      _ => null,
    };
  }
}
