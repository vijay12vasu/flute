import 'dart:collection';
import 'dart:convert';
import 'dart:io' as io;

import 'package:http/http.dart' as http;

import '../../stream_links/stream_link_models.dart';
import '../online_music_models.dart';
import '../online_music_provider.dart';
import '../shared_http_client.dart';

/// Isolated open-catalog music provider backed by the public Audius API
/// (`discoveryprovider.audius.co`).
class AudiusMusicProvider implements OnlineMusicProvider {
  /// Creates an [AudiusMusicProvider].
  AudiusMusicProvider({
    http.Client Function()? httpClientFactory,
    this.cacheTtl = const Duration(minutes: 15),
    DateTime Function()? nowProvider,
  }) : _customClientFactory = httpClientFactory,
       _nowProvider = nowProvider ?? DateTime.now;

  static const int _maxCacheEntries = 36;
  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'User-Agent': 'Flute/1.0',
  };

  final http.Client Function()? _customClientFactory;
  final Duration cacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>
  _searchCache =
      LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>();

  @override
  String get providerId => OnlineSourceProviders.audius;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 20,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty || page > 1) {
      return OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
    }

    final int boundedLimit = limit.clamp(1, 25);
    final String cacheKey = '${trimmed.toLowerCase()}::p$page::l$boundedLimit';
    final DateTime now = _nowProvider().toUtc();
    final ({OnlineSearchPage page, DateTime expiresAt})? cached =
        _searchCache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        return cached.page;
      }
      _searchCache.remove(cacheKey);
    }

    final Uri uri = Uri.https(
      'discoveryprovider.audius.co',
      '/v1/tracks/search',
      <String, String>{
        'query': trimmed,
        'app_name': 'Flute',
        'limit': '$boundedLimit',
      },
    );

    final http.Client client = _acquireClient();
    try {
      final http.Response response = await client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) {
        throw OnlineMusicException(
          'Audius catalog returned HTTP ${response.statusCode}.',
          code: 'audius_http_${response.statusCode}',
        );
      }

      final Object? decoded = jsonDecode(response.body);
      final List<OnlineTrackResult> items = _parseResults(decoded);
      final OnlineSearchPage resultPage = OnlineSearchPage(
        items: items,
        page: 1,
        hasMore: false,
        total: items.length,
      );
      _putCache(cacheKey, resultPage, now.add(cacheTtl));
      return resultPage;
    } on io.SocketException {
      throw const OnlineMusicException(
        'No internet connection — Search requires network access.',
        code: 'audius_offline',
        isNetworkError: true,
      );
    } catch (error) {
      if (error is OnlineMusicException) {
        rethrow;
      }
      throw OnlineMusicException(
        'Audius catalog search failed: $error',
        code: 'audius_search_failed',
      );
    } finally {
      _releaseClient(client);
    }
  }

  List<OnlineTrackResult> _parseResults(Object? decoded) {
    if (decoded is! Map<String, dynamic>) {
      return const <OnlineTrackResult>[];
    }
    final Object? rawList = decoded['data'];
    if (rawList is! List<dynamic>) {
      return const <OnlineTrackResult>[];
    }

    final List<OnlineTrackResult> items = <OnlineTrackResult>[];
    for (final Object? entry in rawList) {
      if (entry is! Map<String, dynamic>) {
        continue;
      }
      final String id = (entry['id']?.toString() ?? '').trim();
      final String title = (entry['title'] as String? ?? '').trim();
      final Map<String, dynamic>? user = entry['user'] as Map<String, dynamic>?;
      final String artist = (user?['name'] as String? ?? '').trim();
      final int? durationSec = (entry['duration'] as num?)?.toInt();
      if (id.isEmpty ||
          title.isEmpty ||
          (durationSec != null && durationSec < 35)) {
        continue;
      }

      final Map<String, dynamic>? artwork =
          entry['artwork'] as Map<String, dynamic>?;
      final String? artUrl =
          (artwork?['480x480'] as String?) ??
          (artwork?['1000x1000'] as String?) ??
          (artwork?['150x150'] as String?);
      final String streamUrl =
          'https://discoveryprovider.audius.co/v1/tracks/$id/stream?app_name=Flute';

      items.add(
        OnlineTrackResult(
          providerId: OnlineSourceProviders.audius,
          remoteId: id,
          title: title,
          artist: artist.isEmpty ? null : artist,
          artistId: user?['id']?.toString(),
          durationMs: durationSec == null ? null : durationSec * 1000,
          artworkUrl: artUrl?.trim().isEmpty == true ? null : artUrl?.trim(),
          encryptedMediaUrl: streamUrl,
        ),
      );
    }

    return List<OnlineTrackResult>.unmodifiable(items);
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final Uri? uri = Uri.tryParse(encryptedMediaUrl.trim());
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.trim().isEmpty) {
      throw const OnlineMusicException(
        'Invalid Audius stream URL.',
        code: 'audius_invalid_stream',
      );
    }
    return <Uri>[uri];
  }

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    return (await resolveAudioCandidates(encryptedMediaUrl, quality)).first;
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    if (retryStep > 0) {
      throw const OnlineMusicException(
        'Audius stream has no lower bitrate fallbacks.',
        code: 'online_fallbacks_exhausted',
      );
    }
    return ResolvedAudioStream(
      streamUri: await resolveAudioStream(streamToken, quality),
      contentType: 'audio/mpeg',
    );
  }

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw const OnlineMusicException(
        'Use AggregatedOnlineMusicProvider to parse pasted links.',
        code: 'unsupported_link',
      );

  @override
  void clearCache() {
    _searchCache.clear();
  }

  void close() {
    clearCache();
  }

  void _putCache(String key, OnlineSearchPage page, DateTime expiresAt) {
    if (_searchCache.length >= _maxCacheEntries) {
      _searchCache.remove(_searchCache.keys.first);
    }
    _searchCache[key] = (page: page, expiresAt: expiresAt);
  }

  http.Client _acquireClient() => SharedHttpClientPool.instance.acquire(
    customFactory: _customClientFactory,
  );

  void _releaseClient(http.Client client) => SharedHttpClientPool.instance
      .release(client, customFactory: _customClientFactory);
}
