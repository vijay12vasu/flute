import 'dart:collection';
import 'dart:io' as io;

import 'package:http/http.dart' as http;

import '../../stream_links/stream_link_models.dart';
import '../online_music_models.dart';
import '../online_music_provider.dart';
import '../shared_http_client.dart';
import '../../core/utils/background_json.dart';

/// Isolated global music metadata provider backed by Apple's free, no-key
/// iTunes Search API (`itunes.apple.com`).
///
/// Surfaces canonical studio titles, official artists, albums, `600x600` artwork,
/// artist/album catalogs, and lightweight Guest MP3 metadata enrichment.
/// Full audio streams are never taken from iTunes 30-second previews; instead,
/// `AggregatedOnlineMusicProvider` bridges `'itunes'` items to full-length
/// audio streams silently behind the scenes.
class ITunesMusicProvider implements OnlineMusicProvider {
  /// Creates an [ITunesMusicProvider].
  ITunesMusicProvider({
    http.Client Function()? httpClientFactory,
    this.cacheTtl = const Duration(minutes: 15),
    DateTime Function()? nowProvider,
  }) : _customClientFactory = httpClientFactory,
       _nowProvider = nowProvider ?? DateTime.now;

  static const int _maxCacheEntries = 48;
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
  String get providerId => OnlineSourceProviders.itunes;

  /// Builds an internal descriptor token carried in `encryptedMediaUrl` so
  /// playback resolution can bridge iTunes studio tracks to full audio.
  static String encodeBridgeToken({
    required String title,
    String? artist,
    int? durationMs,
  }) {
    final String cleanTitle = title.trim();
    final String cleanArtist = (artist ?? '').trim();
    final String dur = durationMs?.toString() ?? '';
    return 'itunes::$cleanTitle::$cleanArtist::$dur';
  }

  /// Decodes a token produced by [encodeBridgeToken], or returns `null`.
  static ({String title, String artist, int? durationMs})? decodeBridgeToken(
    String raw,
  ) {
    if (!raw.startsWith('itunes::')) {
      return null;
    }
    final List<String> parts = raw.split('::');
    if (parts.length < 3) {
      return null;
    }
    return (
      title: parts[1].trim(),
      artist: parts[2].trim(),
      durationMs: parts.length >= 4 ? int.tryParse(parts[3].trim()) : null,
    );
  }

  /// Upgrades an iTunes `100x100bb` thumbnail URL to `600x600bb` HTTPS.
  static String? upgradeArtworkUrl(String? rawUrl) {
    final String clean = rawUrl?.trim() ?? '';
    if (clean.isEmpty) {
      return null;
    }
    final String https = clean.startsWith('http://')
        ? clean.replaceFirst('http://', 'https://')
        : clean;
    return https.replaceAllMapped(
      RegExp(r'/\d+x\d+bb\.(jpg|png|webp)'),
      (Match match) => '/600x600bb.${match[1]}',
    );
  }

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 25,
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

    final int boundedLimit = limit.clamp(1, 35);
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

    final Uri uri = Uri.https('itunes.apple.com', '/search', <String, String>{
      'term': trimmed,
      'media': 'music',
      'entity': 'song',
      'limit': '$boundedLimit',
    });

    final http.Client client = _acquireClient();
    try {
      final http.Response response = await client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) {
        throw OnlineMusicException(
          'Global music catalog returned HTTP ${response.statusCode}.',
          code: 'itunes_http_${response.statusCode}',
        );
      }

      final Object? decoded = await decodeJsonPayload(response.body);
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
        code: 'itunes_offline',
        isNetworkError: true,
      );
    } catch (error) {
      if (error is OnlineMusicException) {
        rethrow;
      }
      throw OnlineMusicException(
        'Global music catalog lookup failed: $error',
        code: 'itunes_lookup_failed',
      );
    } finally {
      _releaseClient(client);
    }
  }

  /// Fetches tracks by an artist via iTunes Lookup (when [artistId] is numeric)
  /// or filtered iTunes Search.
  Future<List<OnlineTrackResult>> fetchArtistTracks(
    String artistName, {
    String? artistId,
    int limit = 30,
  }) async {
    final int? numericId = int.tryParse(artistId?.trim() ?? '');
    if (numericId != null) {
      final Uri lookupUri = Uri.https(
        'itunes.apple.com',
        '/lookup',
        <String, String>{
          'id': '$numericId',
          'entity': 'song',
          'limit': '${limit.clamp(1, 50)}',
        },
      );
      final http.Client client = _acquireClient();
      try {
        final http.Response response = await client
            .get(lookupUri, headers: _headers)
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 200) {
          final List<OnlineTrackResult> parsed = _parseResults(
            await decodeJsonPayload(response.body),
          );
          if (parsed.isNotEmpty) {
            return parsed;
          }
        }
      } catch (_) {
        // Fall through cleanly to term search.
      } finally {
        _releaseClient(client);
      }
    }

    final OnlineSearchPage page = await searchSongs(
      artistName,
      limit: limit.clamp(1, 35),
    );
    final String target = artistName.trim().toLowerCase();
    return page.items
        .where(
          (OnlineTrackResult t) =>
              (t.artist ?? '').toLowerCase().contains(target),
        )
        .toList(growable: false);
  }

  /// Fetches ordered album tracks via iTunes Lookup (`collectionId`) or term
  /// search.
  Future<List<OnlineTrackResult>> fetchAlbumTracks(
    String albumName, {
    String? albumId,
    String? artistName,
    int limit = 35,
  }) async {
    final int? numericId = int.tryParse(albumId?.trim() ?? '');
    if (numericId != null) {
      final Uri lookupUri = Uri.https(
        'itunes.apple.com',
        '/lookup',
        <String, String>{
          'id': '$numericId',
          'entity': 'song',
          'limit': '${limit.clamp(1, 50)}',
        },
      );
      final http.Client client = _acquireClient();
      try {
        final http.Response response = await client
            .get(lookupUri, headers: _headers)
            .timeout(const Duration(seconds: 5));
        if (response.statusCode == 200) {
          final List<OnlineTrackResult> parsed = _parseResults(
            await decodeJsonPayload(response.body),
          );
          if (parsed.isNotEmpty) {
            return parsed;
          }
        }
      } catch (_) {
        // Fall through to term search.
      } finally {
        _releaseClient(client);
      }
    }

    final String q = artistName?.trim().isNotEmpty == true
        ? '$albumName $artistName'
        : albumName;
    final OnlineSearchPage page = await searchSongs(
      q,
      limit: limit.clamp(1, 35),
    );
    final String normAlbum = albumName.trim().toLowerCase();
    final List<OnlineTrackResult> exact = page.items
        .where(
          (OnlineTrackResult t) =>
              (t.album ?? '').toLowerCase().contains(normAlbum),
        )
        .toList(growable: false);
    return exact.isNotEmpty ? exact : page.items;
  }

  /// Best-effort single track metadata lookup for cleaning messy filenames in
  /// Guest Mode.
  Future<OnlineTrackResult?> lookupSingleBestMatch(String query) async {
    final String clean = query.trim();
    if (clean.length < 2) {
      return null;
    }
    try {
      final OnlineSearchPage page = await searchSongs(clean, limit: 5);
      return page.items.isNotEmpty ? page.items.first : null;
    } catch (_) {
      return null;
    }
  }

  List<OnlineTrackResult> _parseResults(Object? decoded) {
    if (decoded is! Map<String, dynamic>) {
      return const <OnlineTrackResult>[];
    }
    final Object? rawList = decoded['results'];
    if (rawList is! List<dynamic>) {
      return const <OnlineTrackResult>[];
    }

    final List<OnlineTrackResult> items = <OnlineTrackResult>[];
    for (final Object? entry in rawList) {
      if (entry is! Map<String, dynamic>) {
        continue;
      }
      final String wrapper = (entry['wrapperType'] as String? ?? '')
          .toLowerCase();
      final String kind = (entry['kind'] as String? ?? '').toLowerCase();
      if (wrapper != 'track' || (kind.isNotEmpty && kind != 'song')) {
        continue;
      }

      final Object? idObj = entry['trackId'];
      final String title = (entry['trackName'] as String? ?? '').trim();
      final String artist = (entry['artistName'] as String? ?? '').trim();
      if (idObj == null || title.isEmpty || artist.isEmpty) {
        continue;
      }

      final int? durationMs = (entry['trackTimeMillis'] as num?)?.toInt();
      if (durationMs != null && durationMs < 35000) {
        continue;
      }

      final String? album = (entry['collectionName'] as String?)?.trim();
      final String? artwork = upgradeArtworkUrl(
        (entry['artworkUrl100'] as String?) ??
            (entry['artworkUrl60'] as String?),
      );
      final String? artistId = entry['artistId']?.toString();
      final String? albumId = entry['collectionId']?.toString();

      items.add(
        OnlineTrackResult(
          providerId: OnlineSourceProviders.itunes,
          remoteId: idObj.toString(),
          title: title,
          artist: artist,
          album: (album == null || album.isEmpty) ? null : album,
          durationMs: durationMs,
          artworkUrl: artwork,
          artistId: artistId,
          albumId: albumId,
          encryptedMediaUrl: encodeBridgeToken(
            title: title,
            artist: artist,
            durationMs: durationMs,
          ),
        ),
      );
    }

    return List<OnlineTrackResult>.unmodifiable(items);
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async {
    final String clean = query.trim();
    if (clean.length < 2) {
      return const <String>[];
    }
    try {
      final OnlineSearchPage page = await searchSongs(clean, limit: 6);
      final List<String> suggestions = <String>[];
      final Set<String> seen = <String>{};
      for (final OnlineTrackResult item in page.items) {
        if (seen.add(item.title.toLowerCase())) {
          suggestions.add(item.title);
          if (suggestions.length >= 5) {
            break;
          }
        }
      }
      return List<String>.unmodifiable(suggestions);
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) => throw const OnlineMusicException(
    'Global catalog items resolve audio through the stream bridge.',
    code: 'itunes_requires_bridge',
  );

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) => throw const OnlineMusicException(
    'Global catalog items resolve audio through the stream bridge.',
    code: 'itunes_requires_bridge',
  );

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) => throw const OnlineMusicException(
    'Global catalog items resolve audio through the stream bridge.',
    code: 'itunes_requires_bridge',
  );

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
