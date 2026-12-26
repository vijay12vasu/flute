import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../shared_http_client.dart';
import '../../core/utils/background_json.dart';

/// Single synced LRC lyric line with millisecond-accurate timestamp.
@immutable
class SyncedLyricLine {
  /// Creates a [SyncedLyricLine].
  const SyncedLyricLine({required this.timestamp, required this.text});

  final Duration timestamp;
  final String text;
}

List<List<Object>> _parseLrcRecords(String rawLrc) =>
    LrclibLyricsService.parseLrcContent(rawLrc)
        .map(
          (SyncedLyricLine line) => <Object>[
            line.timestamp.inMilliseconds,
            line.text,
          ],
        )
        .toList(growable: false);

List<List<Object>> _parseYouTubeCaptionRecords(String rawJson) =>
    LrclibLyricsService.parseYouTubeTimedTextJson3(rawJson)
        .map(
          (SyncedLyricLine line) => <Object>[
            line.timestamp.inMilliseconds,
            line.text,
          ],
        )
        .toList(growable: false);

/// Resolved lyrics payload from LRCLIB (cached strictly in RAM).
@immutable
class TrackLyricsResult {
  /// Creates a [TrackLyricsResult].
  const TrackLyricsResult({
    required this.title,
    this.artist,
    this.syncedLines = const <SyncedLyricLine>[],
    this.plainLyrics,
    this.duration,
    this.wasSyncedDowngraded = false,
  });

  final String title;
  final String? artist;
  final List<SyncedLyricLine> syncedLines;
  final String? plainLyrics;
  final Duration? duration;

  /// True when timestamps were withheld because their source duration did not
  /// match the audio currently playing.
  final bool wasSyncedDowngraded;

  bool get hasSynced => syncedLines.isNotEmpty;

  bool get hasAnyLyrics =>
      hasSynced || (plainLyrics != null && plainLyrics!.trim().isNotEmpty);

  bool get isUnsynced =>
      !hasSynced && plainLyrics != null && plainLyrics!.trim().isNotEmpty;

  /// Returns the zero-based active index inside [syncedLines] for [position],
  /// or `-1` before the first timestamp.
  int activeLineIndexAt(Duration position) {
    if (syncedLines.isEmpty) {
      return -1;
    }
    final int targetMs = position.inMilliseconds;
    int low = 0;
    int high = syncedLines.length - 1;
    int result = -1;
    while (low <= high) {
      final int mid = (low + high) >> 1;
      if (syncedLines[mid].timestamp.inMilliseconds <= targetMs) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }
}

/// Fetches synced and plain lyrics from LRCLIB (`https://lrclib.net/api/...`)
/// with a bounded RAM cache and zero local disk storage.
class LrclibLyricsService {
  /// Creates an [LrclibLyricsService].
  LrclibLyricsService({
    http.Client Function()? httpClientFactory,
    this.cacheTtl = const Duration(minutes: 30),
    DateTime Function()? nowProvider,
  }) : _customClientFactory = httpClientFactory,
       _nowProvider = nowProvider ?? DateTime.now;

  static const int _maxCacheEntries = 40;
  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'User-Agent': 'Flute/1.0 (https://github.com/flute)',
  };

  static final RegExp _lrcLineTag = RegExp(
    r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]',
  );
  static final RegExp _lrcOffsetTag = RegExp(
    r'\[offset\s*:\s*([+-]?\d+)\]',
    caseSensitive: false,
  );
  static final RegExp _noiseParens = RegExp(
    r'\s*[\(\[][^)\]]*(official|lyric|lyrics|audio|video|from|hd|4k|full|remaster|feat\.?|ft\.?|version|visualizer)[^)\]]*[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _trailingPipeNoise = RegExp(
    r'\s*(\||\-|–)\s*(official.*|lyric.*|full song.*|hd|4k|audio.*|video.*)$',
    caseSensitive: false,
  );
  static final RegExp _featSuffix = RegExp(
    r'\s+(feat\.?|ft\.?)\s+.*$',
    caseSensitive: false,
  );

  /// Cleans messy track titles (strips `(From "...")`, `[Official Video]`,
  /// `| Lyric Video`, `(feat. ...)`, `- Official Audio`) prior to LRCLIB
  /// lyrics queries.
  static String sanitizeTitleForLyrics(String rawTitle) {
    String clean = rawTitle.replaceAll(_noiseParens, ' ');
    clean = clean.replaceAll(_trailingPipeNoise, ' ');
    clean = clean.replaceAll(_featSuffix, ' ');
    return clean.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Cleans artist metadata (`- Topic`, comma-separated secondary artists).
  static String sanitizeArtistForLyrics(String? rawArtist) {
    return (rawArtist ?? '')
        .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
        .split(',')
        .first
        .trim();
  }

  final http.Client Function()? _customClientFactory;
  final Duration cacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<String, ({TrackLyricsResult result, DateTime expiresAt})>
  _cache =
      LinkedHashMap<String, ({TrackLyricsResult result, DateTime expiresAt})>();

  /// Searches LRCLIB by lyric phrase [snippet] and returns top matching
  /// `(trackName, artistName)` pairs when direct catalog matches are sparse.
  Future<List<({String trackName, String artistName})>> searchByLyricSnippet(
    String snippet, {
    int limit = 3,
  }) async {
    final String clean = snippet.trim();
    if (clean.length < 4) {
      return const <({String trackName, String artistName})>[];
    }
    final http.Client client = _acquireClient();
    try {
      final Uri uri = Uri.https('lrclib.net', '/api/search', <String, String>{
        'q': clean,
      });
      final http.Response response = await client
          .get(uri, headers: _headers)
          .timeout(const Duration(milliseconds: 2000));
      if (response.statusCode != 200) {
        return const <({String trackName, String artistName})>[];
      }
      final Object? decoded = await decodeJsonPayload(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (decoded is! List<dynamic>) {
        return const <({String trackName, String artistName})>[];
      }

      final String normSnippet = clean
          .toLowerCase()
          .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final List<String> snippetTokens = normSnippet
          .split(' ')
          .where((String w) => w.length >= 2)
          .toList(growable: false);

      final Map<String, ({String trackName, String artistName, int score})>
      scored =
          <String, ({String trackName, String artistName, int score})>{};
      int orderBias = decoded.length;
      for (final Map<String, dynamic> entry
          in decoded.whereType<Map<String, dynamic>>()) {
        orderBias -= 1;
        final String trackName = ((entry['trackName'] as String?) ?? '').trim();
        final String artistName = sanitizeArtistForLyrics(
          entry['artistName'] as String?,
        );
        if (trackName.isEmpty) {
          continue;
        }
        final String rawLyrics =
            ((entry['plainLyrics'] as String?) ??
                    (entry['syncedLyrics'] as String?) ??
                    '')
                .toLowerCase()
                .replaceAll(_lrcLineTag, ' ')
                .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
                .replaceAll(RegExp(r'\s+'), ' ')
                .trim();
        int score = orderBias;
        if (rawLyrics.isNotEmpty && normSnippet.isNotEmpty) {
          if (rawLyrics.contains(normSnippet)) {
            score += 5000;
          } else if (snippetTokens.isNotEmpty) {
            final int tokenHits = snippetTokens
                .where((String t) => rawLyrics.contains(t))
                .length;
            score += tokenHits * 250;
          }
        }
        if (((entry['syncedLyrics'] as String?) ?? '').trim().isNotEmpty) {
          score += 50;
        }
        final String key =
            '${trackName.toLowerCase()}::${artistName.toLowerCase()}';
        final existing = scored[key];
        if (existing == null || score > existing.score) {
          scored[key] = (
            trackName: trackName,
            artistName: artistName,
            score: score,
          );
        }
      }

      final List<({String trackName, String artistName, int score})> sorted =
          scored.values.toList()..sort((a, b) => b.score.compareTo(a.score));
      return List<({String trackName, String artistName})>.unmodifiable(
        sorted
            .take(limit)
            .map((e) => (trackName: e.trackName, artistName: e.artistName)),
      );
    } catch (_) {
      return const <({String trackName, String artistName})>[];
    } finally {
      _releaseClient(client);
    }
  }

  /// Parses an LRC string containing `[mm:ss.xx]` timestamps into sorted
  /// [SyncedLyricLine] entries.
  static List<SyncedLyricLine> parseLrcContent(String? rawLrc) {
    if (rawLrc == null || rawLrc.trim().isEmpty) {
      return const <SyncedLyricLine>[];
    }

    final int offsetMs =
        int.tryParse(_lrcOffsetTag.firstMatch(rawLrc)?.group(1) ?? '') ?? 0;
    final List<SyncedLyricLine> parsed = <SyncedLyricLine>[];
    for (final String rawLine in const LineSplitter().convert(rawLrc)) {
      final List<RegExpMatch> matches = _lrcLineTag
          .allMatches(rawLine)
          .toList(growable: false);
      if (matches.isEmpty) {
        continue;
      }

      final String cleanText = rawLine.replaceAll(_lrcLineTag, '').trim();
      if (cleanText.isEmpty) {
        continue;
      }

      for (final RegExpMatch m in matches) {
        final int minutes = int.tryParse(m.group(1) ?? '') ?? 0;
        final int seconds = int.tryParse(m.group(2) ?? '') ?? 0;
        final String fracRaw = m.group(3) ?? '0';
        final int millis = switch (fracRaw.length) {
          0 => 0,
          1 => (int.tryParse(fracRaw) ?? 0) * 100,
          2 => (int.tryParse(fracRaw) ?? 0) * 10,
          _ => int.tryParse(fracRaw.substring(0, 3)) ?? 0,
        };
        parsed.add(
          SyncedLyricLine(
            timestamp: Duration(
              milliseconds: math.max(
                0,
                minutes * Duration.microsecondsPerMinute ~/ 1000 +
                    seconds * Duration.microsecondsPerSecond ~/ 1000 +
                    millis +
                    offsetMs,
              ),
            ),
            text: cleanText,
          ),
        );
      }
    }

    parsed.sort(
      (SyncedLyricLine a, SyncedLyricLine b) =>
          a.timestamp.compareTo(b.timestamp),
    );
    return List<SyncedLyricLine>.unmodifiable(parsed);
  }

  /// Parses unusually large LRC payloads away from the UI isolate.
  static Future<List<SyncedLyricLine>> parseLrcContentOffThread(
    String? rawLrc,
  ) async {
    if (rawLrc == null || rawLrc.length < 32 * 1024) {
      return parseLrcContent(rawLrc);
    }
    final List<List<Object>> rows = await compute<String, List<List<Object>>>(
      _parseLrcRecords,
      rawLrc,
    );
    return List<SyncedLyricLine>.unmodifiable(
      rows.map(
        (List<Object> row) => SyncedLyricLine(
          timestamp: Duration(milliseconds: row[0] as int),
          text: row[1] as String,
        ),
      ),
    );
  }

  /// Fetches synced or plain lyrics through Flute's **5-Layer Waterfall**:
  /// 1. LRCLIB (`/api/get` -> `/api/search` title+artist -> relaxed keyword search)
  /// 2. JioSaavn Native Lyrics (`lyrics.get` via song lookup)
  /// 3. YouTube Music Lyrics Shelf (`music.youtube.com/youtubei/v1/next` + `browse`)
  /// 4. YouTube Timed Captions (`timedtext` `fmt=json3` -> synced timestamps)
  /// 5. `lyrics.ovh` plain fallback
  ///
  /// Returns an empty [TrackLyricsResult] if all 5 layers have no match.
  Future<TrackLyricsResult> fetchLyrics({
    required String title,
    String? artist,
    Duration? duration,
    String? sourceUrl,
    String? remoteId,
  }) async {
    final String cleanTitle = sanitizeTitleForLyrics(title);
    final String cleanArtist = sanitizeArtistForLyrics(artist);
    if (cleanTitle.isEmpty) {
      return TrackLyricsResult(title: title, artist: artist);
    }

    final String cacheKey =
        '${cleanTitle.toLowerCase()}::${cleanArtist.toLowerCase()}::${duration?.inMilliseconds ?? 0}';
    final DateTime now = _nowProvider().toUtc();
    final ({TrackLyricsResult result, DateTime expiresAt})? cached =
        _cache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        return cached.result;
      }
      _cache.remove(cacheKey);
    }

    final http.Client client = _acquireClient();
    try {
      // Layer 1: LRCLIB exact -> full query search -> relaxed keyword fallback
      TrackLyricsResult? resolved = await _tryGetExact(
        client: client,
        title: cleanTitle,
        artist: cleanArtist,
        duration: duration,
      );

      TrackLyricsResult? searchResult;
      final bool directNeedsCloserMatch =
          resolved?.hasSynced == true &&
          _durationDelta(resolved!.duration, duration) != null &&
          _durationDelta(resolved.duration, duration)! >
              const Duration(seconds: 3);
      if (resolved == null || !resolved.hasSynced || directNeedsCloserMatch) {
        searchResult = await _trySearchFallback(
          client: client,
          title: cleanTitle,
          artist: cleanArtist,
          duration: duration,
        );
      }
      if (resolved == null) {
        resolved = searchResult;
      } else if (!resolved.hasSynced && searchResult?.hasSynced == true) {
        resolved = searchResult;
      } else if (directNeedsCloserMatch && searchResult?.hasSynced == true) {
        final Duration? directDelta = _durationDelta(
          resolved.duration,
          duration,
        );
        final Duration? searchDelta = _durationDelta(
          searchResult!.duration,
          duration,
        );
        if (directDelta != null &&
            searchDelta != null &&
            searchDelta < directDelta) {
          resolved = searchResult;
        }
      } else if (resolved.isUnsynced && searchResult?.isUnsynced == true) {
        resolved = searchResult;
      }

      // Layer 2: JioSaavn Native Lyrics
      resolved ??= await _tryJioSaavnLyrics(
        client: client,
        title: cleanTitle,
        artist: cleanArtist,
        remoteId: remoteId,
      );

      // Layer 3 & 4: YouTube Music Lyrics Shelf + YouTube Timed Captions (json3)
      final String? ytVideoId = _extractYouTubeVideoId(sourceUrl, remoteId);
      if (resolved == null && ytVideoId != null) {
        resolved = await _tryYtMusicLyricsShelf(
          client: client,
          videoId: ytVideoId,
          title: cleanTitle,
          artist: cleanArtist,
        );
        resolved ??= await _tryYouTubeTimedCaptions(
          client: client,
          videoId: ytVideoId,
          title: cleanTitle,
          artist: cleanArtist,
        );
      }

      // Layer 5: lyrics.ovh plain fallback
      if (resolved == null && cleanArtist.isNotEmpty) {
        resolved = await _tryLyricsOvhFallback(
          client: client,
          title: cleanTitle,
          artist: cleanArtist,
        );
      }

      final TrackLyricsResult finalResult =
          resolved ?? TrackLyricsResult(title: cleanTitle, artist: artist);
      _putCache(cacheKey, finalResult, now.add(cacheTtl));
      return finalResult;
    } catch (_) {
      return TrackLyricsResult(title: cleanTitle, artist: artist);
    } finally {
      _releaseClient(client);
    }
  }

  /// Parses YouTube `timedtext?fmt=json3` JSON into sorted synced lyric lines.
  @visibleForTesting
  static List<SyncedLyricLine> parseYouTubeTimedTextJson3(String rawJson) {
    if (rawJson.trim().isEmpty) {
      return const <SyncedLyricLine>[];
    }
    try {
      final Object? decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return const <SyncedLyricLine>[];
      }
      final Object? eventsRaw = decoded['events'];
      if (eventsRaw is! List<dynamic>) {
        return const <SyncedLyricLine>[];
      }
      final List<SyncedLyricLine> lines = <SyncedLyricLine>[];
      for (final Map<String, dynamic> ev
          in eventsRaw.whereType<Map<String, dynamic>>()) {
        final int? startMs = (ev['tStartMs'] as num?)?.toInt();
        final Object? segsRaw = ev['segs'];
        if (startMs == null || segsRaw is! List<dynamic>) {
          continue;
        }
        final StringBuffer buf = StringBuffer();
        for (final Map<String, dynamic> seg
            in segsRaw.whereType<Map<String, dynamic>>()) {
          final String? utf8Text = seg['utf8'] as String?;
          if (utf8Text != null) {
            buf.write(utf8Text);
          }
        }
        final String text = buf
            .toString()
            .replaceAll('\n', ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (text.isEmpty || text == '[Music]' || text == '♪') {
          continue;
        }
        lines.add(
          SyncedLyricLine(
            timestamp: Duration(milliseconds: startMs < 0 ? 0 : startMs),
            text: text,
          ),
        );
      }
      lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      return List<SyncedLyricLine>.unmodifiable(lines);
    } catch (_) {
      return const <SyncedLyricLine>[];
    }
  }

  /// Parses large YouTube caption payloads off the UI isolate.
  static Future<List<SyncedLyricLine>> parseYouTubeTimedTextJson3OffThread(
    String rawJson,
  ) async {
    if (rawJson.length < 32 * 1024) {
      return parseYouTubeTimedTextJson3(rawJson);
    }
    final List<List<Object>> rows = await compute<String, List<List<Object>>>(
      _parseYouTubeCaptionRecords,
      rawJson,
    );
    return List<SyncedLyricLine>.unmodifiable(
      rows.map(
        (List<Object> row) => SyncedLyricLine(
          timestamp: Duration(milliseconds: row[0] as int),
          text: row[1] as String,
        ),
      ),
    );
  }

  String? _extractYouTubeVideoId(String? sourceUrl, String? remoteId) {
    final String? r = remoteId?.trim();
    if (r != null && RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(r)) {
      return r;
    }
    if (sourceUrl != null && sourceUrl.trim().isNotEmpty) {
      final Uri? uri = Uri.tryParse(sourceUrl.trim());
      final String? v = uri?.queryParameters['v'];
      if (v != null && RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(v)) {
        return v;
      }
      if (uri != null &&
          uri.host.contains('youtu.be') &&
          uri.pathSegments.isNotEmpty) {
        final String seg = uri.pathSegments.first;
        if (RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(seg)) {
          return seg;
        }
      }
    }
    return null;
  }

  Future<TrackLyricsResult?> _tryJioSaavnLyrics({
    required http.Client client,
    required String title,
    required String artist,
    String? remoteId,
  }) async {
    try {
      String? lyricsId;
      if (remoteId != null &&
          !remoteId.startsWith('online:') &&
          !remoteId.contains(':')) {
        lyricsId = remoteId.trim();
      }
      if (lyricsId == null || lyricsId.isEmpty) {
        final Uri searchUri = Uri.https(
          'www.jiosaavn.com',
          '/api.php',
          <String, String>{
            '__call': 'search.getResults',
            '_format': 'json',
            '_marker': '0',
            'api_version': '4',
            'ctx': 'web6dot0',
            'q': artist.isEmpty ? title : '$title $artist',
            'p': '1',
            'n': '3',
          },
        );
        final http.Response searchRes = await client
            .get(searchUri, headers: _headers)
            .timeout(const Duration(seconds: 4));
        if (searchRes.statusCode == 200) {
          final Object? decoded = await decodeJsonPayload(
            utf8.decode(searchRes.bodyBytes, allowMalformed: true),
          );
          if (decoded is Map<String, dynamic> &&
              decoded['results'] is List<dynamic>) {
            final List<dynamic> list = decoded['results'] as List<dynamic>;
            for (final Map<String, dynamic> item
                in list.whereType<Map<String, dynamic>>()) {
              final Object? hasLyrics =
                  (item['more_info'] as Map<String, dynamic>?)?['has_lyrics'] ??
                  item['has_lyrics'];
              final bool flagged =
                  hasLyrics == true ||
                  (hasLyrics is String && hasLyrics.toLowerCase() == 'true');
              if (flagged && item['id'] is String) {
                lyricsId = item['id'] as String;
                break;
              }
            }
          }
        }
      }
      if (lyricsId == null || lyricsId.isEmpty) {
        return null;
      }
      final Uri lyricsUri = Uri.https(
        'www.jiosaavn.com',
        '/api.php',
        <String, String>{
          '__call': 'lyrics.get',
          '_format': 'json',
          '_marker': '0',
          'lyrics_id': lyricsId,
        },
      );
      final http.Response lRes = await client
          .get(lyricsUri, headers: _headers)
          .timeout(const Duration(seconds: 4));
      if (lRes.statusCode != 200) {
        return null;
      }
      final Object? lJson = await decodeJsonPayload(
        utf8.decode(lRes.bodyBytes, allowMalformed: true),
      );
      if (lJson is Map<String, dynamic> && lJson['lyrics'] is String) {
        final String clean = (lJson['lyrics'] as String)
            .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
            .replaceAll(RegExp(r'<[^>]+>'), '')
            .trim();
        if (clean.isNotEmpty) {
          return TrackLyricsResult(
            title: title,
            artist: artist.isEmpty ? null : artist,
            plainLyrics: clean,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  Future<TrackLyricsResult?> _tryYtMusicLyricsShelf({
    required http.Client client,
    required String videoId,
    required String title,
    required String artist,
  }) async {
    try {
      final Map<String, Object?> ctx = <String, Object?>{
        'context': <String, Object?>{
          'client': <String, Object?>{
            'clientName': 'WEB_REMIX',
            'clientVersion': '1.20240812.01.00',
            'hl': 'en',
          },
        },
      };
      final http.Response nextRes = await client
          .post(
            Uri.https(
              'music.youtube.com',
              '/youtubei/v1/next',
              <String, String>{'prettyPrint': 'false'},
            ),
            headers: const <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, Object?>{...ctx, 'videoId': videoId}),
          )
          .timeout(const Duration(seconds: 4));
      if (nextRes.statusCode != 200) {
        return null;
      }
      final RegExpMatch? browseMatch =
          RegExp(
            r'"browseId"\s*:\s*"(MPLYt_[^"]+)"',
          ).firstMatch(utf8.decode(nextRes.bodyBytes, allowMalformed: true)) ??
          RegExp(r'"browseId"\s*:\s*"([^"]+)"')
              .firstMatch(utf8.decode(nextRes.bodyBytes, allowMalformed: true));
      final String? browseId = browseMatch?.group(1);
      if (browseId == null || !browseId.startsWith('MPLYt_')) {
        return null;
      }
      final http.Response browseRes = await client
          .post(
            Uri.https(
              'music.youtube.com',
              '/youtubei/v1/browse',
              <String, String>{'prettyPrint': 'false'},
            ),
            headers: const <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, Object?>{...ctx, 'browseId': browseId}),
          )
          .timeout(const Duration(seconds: 4));
      if (browseRes.statusCode != 200) {
        return null;
      }
      final Object? decoded = await decodeJsonPayload(
        utf8.decode(browseRes.bodyBytes, allowMalformed: true),
      );
      final String? extracted = _extractDeepTextRun(decoded);
      if (extracted != null && extracted.trim().length > 20) {
        return TrackLyricsResult(
          title: title,
          artist: artist.isEmpty ? null : artist,
          plainLyrics: extracted.trim(),
        );
      }
    } catch (_) {}
    return null;
  }

  String? _extractDeepTextRun(Object? node) {
    if (node is Map<String, dynamic>) {
      if (node.containsKey('musicDescriptionShelfRenderer')) {
        final Object? shelf = node['musicDescriptionShelfRenderer'];
        if (shelf is Map<String, dynamic> &&
            shelf['description'] is Map<String, dynamic>) {
          final Object? runs =
              (shelf['description'] as Map<String, dynamic>)['runs'];
          if (runs is List<dynamic>) {
            return runs
                .whereType<Map<String, dynamic>>()
                .map((r) => (r['text'] as String?) ?? '')
                .join();
          }
        }
      }
      for (final Object? v in node.values) {
        final String? hit = _extractDeepTextRun(v);
        if (hit != null && hit.trim().isNotEmpty) {
          return hit;
        }
      }
    } else if (node is List<dynamic>) {
      for (final Object? v in node) {
        final String? hit = _extractDeepTextRun(v);
        if (hit != null && hit.trim().isNotEmpty) {
          return hit;
        }
      }
    }
    return null;
  }

  Future<TrackLyricsResult?> _tryYouTubeTimedCaptions({
    required http.Client client,
    required String videoId,
    required String title,
    required String artist,
  }) async {
    try {
      final http.Response watchRes = await client
          .get(
            Uri.https('www.youtube.com', '/watch', <String, String>{
              'v': videoId,
            }),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 4));
      if (watchRes.statusCode != 200) {
        return null;
      }
      final RegExpMatch? capMatch = RegExp(
        r'"baseUrl"\s*:\s*"(https:[^"]*timedtext[^"]*)"',
      ).firstMatch(utf8.decode(watchRes.bodyBytes, allowMalformed: true));
      final String rawCapUrl = (capMatch?.group(1) ?? '')
          .replaceAll(r'\u0026', '&')
          .replaceAll(r'\/', '/');
      if (rawCapUrl.isEmpty) {
        return null;
      }
      final Uri? parsed = Uri.tryParse(rawCapUrl);
      if (parsed == null) {
        return null;
      }
      final Map<String, String> params = Map<String, String>.from(
        parsed.queryParameters,
      )..['fmt'] = 'json3';
      final Uri json3Uri = parsed.replace(queryParameters: params);
      final http.Response capRes = await client
          .get(json3Uri, headers: _headers)
          .timeout(const Duration(seconds: 4));
      if (capRes.statusCode != 200) {
        return null;
      }
      final List<SyncedLyricLine> synced =
          await parseYouTubeTimedTextJson3OffThread(
            utf8.decode(capRes.bodyBytes, allowMalformed: true),
          );
      if (synced.isNotEmpty) {
        return TrackLyricsResult(
          title: title,
          artist: artist.isEmpty ? null : artist,
          syncedLines: synced,
        );
      }
    } catch (_) {}
    return null;
  }

  Future<TrackLyricsResult?> _tryLyricsOvhFallback({
    required http.Client client,
    required String title,
    required String artist,
  }) async {
    try {
      final Uri uri = Uri.https(
        'api.lyrics.ovh',
        '/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}',
      );
      final http.Response response = await client
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) {
        return null;
      }
      final Object? decoded = await decodeJsonPayload(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (decoded is Map<String, dynamic> && decoded['lyrics'] is String) {
        final String clean = (decoded['lyrics'] as String).trim();
        if (clean.isNotEmpty) {
          return TrackLyricsResult(
            title: title,
            artist: artist,
            plainLyrics: clean,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  Future<TrackLyricsResult?> _tryGetExact({
    required http.Client client,
    required String title,
    required String artist,
    required Duration? duration,
  }) async {
    if (artist.isEmpty) {
      return null;
    }
    final Map<String, String> params = <String, String>{
      'track_name': title,
      'artist_name': artist,
      if (duration != null && duration.inSeconds > 0)
        'duration': duration.inSeconds.toString(),
    };
    final Uri uri = Uri.https('lrclib.net', '/api/get', params);
    final http.Response response = await client
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      return null;
    }
    final Object? decoded = await decodeJsonPayload(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    if (decoded['trackName'] is! String || decoded['artistName'] is! String) {
      return null;
    }
    final TrackLyricsResult parsed = await _fromJson(
      decoded,
      fallbackTitle: title,
      fallbackArtist: artist,
    );
    if (!_candidateMatches(parsed, title: title, artist: artist)) return null;
    return _validateCandidateDuration(
      parsed,
      expected: duration,
      exactTitleAndArtist: _isExactTitleAndArtist(
        parsed,
        title: title,
        artist: artist,
      ),
    );
  }

  Future<TrackLyricsResult?> _trySearchFallback({
    required http.Client client,
    required String title,
    required String artist,
    required Duration? duration,
  }) async {
    final String q = artist.isEmpty ? title : '$title $artist';
    final Uri uri = Uri.https('lrclib.net', '/api/search', <String, String>{
      'q': q,
    });
    final http.Response response = await client
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      return null;
    }
    final Object? decoded = await decodeJsonPayload(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
    if (decoded is! List<dynamic> || decoded.isEmpty) {
      return null;
    }

    TrackLyricsResult? bestPlain;
    TrackLyricsResult? bestSynced;
    double bestPlainScore = -1;
    double bestSyncedScore = -1;
    int? bestSyncedDeltaMs;
    double bestSyncedTitleOverlap = -1;
    for (final Map<String, dynamic> entry
        in decoded.whereType<Map<String, dynamic>>()) {
      if (entry['trackName'] is! String || entry['artistName'] is! String) {
        continue;
      }
      final TrackLyricsResult candidate = await _fromJson(
        entry,
        fallbackTitle: title,
        fallbackArtist: artist,
      );
      if (!_candidateMatches(candidate, title: title, artist: artist)) continue;
      final double score = _candidateScore(
        candidate,
        title: title,
        artist: artist,
        expected: duration,
      );
      final TrackLyricsResult validated = _validateCandidateDuration(
        candidate,
        expected: duration,
        exactTitleAndArtist: _isExactTitleAndArtist(
          candidate,
          title: title,
          artist: artist,
        ),
      );
      if (validated.hasSynced) {
        final int? deltaMs = _durationDelta(
          validated.duration,
          duration,
        )?.inMilliseconds;
        final double titleOverlap = _tokenOverlap(title, validated.title);
        if (_isBetterSyncedCandidate(
          best: bestSynced,
          bestScore: bestSyncedScore,
          bestDeltaMs: bestSyncedDeltaMs,
          bestTitleOverlap: bestSyncedTitleOverlap,
          candidateScore: score,
          candidateDeltaMs: deltaMs,
          candidateTitleOverlap: titleOverlap,
          expectedDuration: duration,
        )) {
          bestSynced = validated;
          bestSyncedScore = score;
          bestSyncedDeltaMs = deltaMs;
          bestSyncedTitleOverlap = titleOverlap;
        }
      } else if (validated.hasAnyLyrics && score > bestPlainScore) {
        bestPlain = validated;
        bestPlainScore = score;
      }
    }
    return bestSynced ?? bestPlain;
  }

  static bool _isBetterSyncedCandidate({
    required TrackLyricsResult? best,
    required double bestScore,
    required int? bestDeltaMs,
    required double bestTitleOverlap,
    required double candidateScore,
    required int? candidateDeltaMs,
    required double candidateTitleOverlap,
    required Duration? expectedDuration,
  }) {
    if (best == null) {
      return true;
    }
    if (expectedDuration != null && expectedDuration.inMilliseconds > 0) {
      final bool candWithin3s =
          candidateDeltaMs != null && candidateDeltaMs <= 3000;
      final bool bestWithin3s = bestDeltaMs != null && bestDeltaMs <= 3000;
      if (candWithin3s != bestWithin3s) {
        return candWithin3s;
      }
      if (candidateDeltaMs != null && bestDeltaMs != null) {
        if ((candidateTitleOverlap - bestTitleOverlap).abs() <= 0.25 &&
            candidateDeltaMs != bestDeltaMs) {
          return candidateDeltaMs < bestDeltaMs;
        }
      } else if (candidateDeltaMs != null && bestDeltaMs == null) {
        return true;
      } else if (candidateDeltaMs == null && bestDeltaMs != null) {
        return false;
      }
    }
    return candidateScore > bestScore;
  }

  Future<TrackLyricsResult> _fromJson(
    Map<String, dynamic> json, {
    required String fallbackTitle,
    required String fallbackArtist,
  }) async {
    final List<SyncedLyricLine> synced = await parseLrcContentOffThread(
      json['syncedLyrics'] as String?,
    );
    final String? plainRaw = json['plainLyrics'] as String?;
    final String? plain = plainRaw != null && plainRaw.trim().isNotEmpty
        ? plainRaw.trim()
        : null;
    return TrackLyricsResult(
      title: (json['trackName'] as String?)?.trim().isNotEmpty == true
          ? (json['trackName'] as String).trim()
          : fallbackTitle,
      artist: (json['artistName'] as String?)?.trim().isNotEmpty == true
          ? (json['artistName'] as String).trim()
          : (fallbackArtist.isEmpty ? null : fallbackArtist),
      syncedLines: synced,
      plainLyrics: plain,
      duration: _durationFromJson(json['duration']),
    );
  }

  static Duration? _durationFromJson(Object? raw) {
    if (raw is num && raw > 0) {
      return Duration(milliseconds: (raw * 1000).round());
    }
    return null;
  }

  static String _normalizedWords(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r"[^\p{L}\p{N}]+", unicode: true), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  static Set<String> _tokens(String value) =>
      _normalizedWords(value)
          .split(' ')
          .where((String token) => token.isNotEmpty)
          .toSet();

  static double _tokenOverlap(String expected, String candidate) {
    final Set<String> expectedTokens = _tokens(expected);
    final Set<String> candidateTokens = _tokens(candidate);
    if (expectedTokens.isEmpty || candidateTokens.isEmpty) return 0;
    final int overlap = expectedTokens.intersection(candidateTokens).length;
    return overlap / expectedTokens.length;
  }

  static bool _candidateMatches(
    TrackLyricsResult candidate, {
    required String title,
    required String artist,
  }) {
    if (!candidate.hasAnyLyrics || _tokenOverlap(title, candidate.title) < .6) {
      return false;
    }
    if (artist.trim().isEmpty ||
        _normalizedWords(artist) == 'unknown' ||
        _normalizedWords(artist) == 'unknown artist') {
      return true;
    }
    return _tokenOverlap(artist, candidate.artist ?? '') > 0;
  }

  static bool _isExactTitleAndArtist(
    TrackLyricsResult candidate, {
    required String title,
    required String artist,
  }) =>
      _normalizedWords(title) == _normalizedWords(candidate.title) &&
      _tokenOverlap(artist, candidate.artist ?? '') >= .8;

  static double _candidateScore(
    TrackLyricsResult candidate, {
    required String title,
    required String artist,
    required Duration? expected,
  }) {
    final double titleScore = _tokenOverlap(title, candidate.title);
    final double artistScore = artist.trim().isEmpty
        ? 0
        : _tokenOverlap(artist, candidate.artist ?? '');
    final double durationPenalty =
        expected == null || candidate.duration == null
        ? 0
        : (candidate.duration! - expected).inSeconds.abs() / 30;
    return titleScore * 4 + artistScore * 3 - durationPenalty;
  }

  static TrackLyricsResult _validateCandidateDuration(
    TrackLyricsResult candidate, {
    required Duration? expected,
    required bool exactTitleAndArtist,
  }) {
    if (!candidate.hasSynced || expected == null) return candidate;
    final Duration? actual = candidate.duration;
    final Duration delta = actual == null
        ? const Duration(days: 36500)
        : Duration(microseconds: (actual - expected).inMicroseconds.abs());
    if (delta <= const Duration(seconds: 4) ||
        (delta <= const Duration(seconds: 6) && exactTitleAndArtist)) {
      return candidate;
    }
    return TrackLyricsResult(
      title: candidate.title,
      artist: candidate.artist,
      plainLyrics:
          candidate.plainLyrics ??
          candidate.syncedLines
              .map((SyncedLyricLine line) => line.text)
              .join('\n'),
      duration: candidate.duration,
      wasSyncedDowngraded: true,
    );
  }

  static Duration? _durationDelta(Duration? candidate, Duration? expected) {
    if (candidate == null || expected == null) return null;
    return Duration(microseconds: (candidate - expected).inMicroseconds.abs());
  }

  void _putCache(String key, TrackLyricsResult result, DateTime expiresAt) {
    while (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = (result: result, expiresAt: expiresAt);
  }

  void clearCache() {
    _cache.clear();
    _translationCache.clear();
  }

  /// Encodes translated lyric lines cleanly for persistence in Drift
  /// `Tracks.translatedLyricsCacheJson`.
  static String encodeTranslatedCache({
    required String targetLang,
    required List<String> lines,
  }) => jsonEncode(<String, Object?>{'lang': targetLang, 'lines': lines});

  /// Decodes persisted translated lyrics if matching [targetLang], or returns `null`.
  static List<String>? decodeTranslatedCache(
    String? rawJson, {
    required String targetLang,
  }) {
    if (rawJson == null || rawJson.trim().isEmpty) {
      return null;
    }
    try {
      final Object? decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic> &&
          decoded['lang'] == targetLang &&
          decoded['lines'] is List<dynamic>) {
        return (decoded['lines'] as List<dynamic>).whereType<String>().toList(
          growable: false,
        );
      }
    } catch (_) {}
    return null;
  }

  final LinkedHashMap<String, List<String>> _translationCache =
      LinkedHashMap<String, List<String>>();

  static const Set<String> _englishIndicators = <String>{
    'the',
    'and',
    'you',
    'your',
    'youre',
    'i',
    'im',
    'ive',
    'ill',
    'to',
    'is',
    'are',
    'was',
    'were',
    'in',
    'it',
    'its',
    'my',
    'me',
    'we',
    'that',
    'this',
    'of',
    'on',
    'for',
    'with',
    'be',
    'not',
    'dont',
    'cant',
    'wont',
    'all',
    'just',
    'like',
    'when',
    'know',
    'what',
    'from',
    'have',
    'but',
    'so',
  };

  static const Set<String> _nonEnglishLatinIndicators = <String>{
    'hai',
    'hum',
    'tum',
    'dil',
    'tera',
    'mera',
    'meri',
    'tere',
    'mere',
    'pyar',
    'kaun',
    'kyun',
    'yaad',
    'nahi',
    'mein',
    'naan',
    'nee',
    'un',
    'kadhal',
    'oru',
    'en',
    'que',
    'por',
    'con',
    'una',
    'para',
    'dans',
    'pour',
    'est',
    'je',
    'tu',
  };

  /// Detects whether [lines] are predominantly English lyrics so the UI can
  /// automatically hide redundant `文A` translation toggles on English songs.
  static bool isProbablyEnglish(List<String> lines) {
    final List<String> sample = lines
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .take(24)
        .toList(growable: false);
    if (sample.isEmpty) {
      return false;
    }

    int asciiLetters = 0;
    int nonAsciiLetters = 0;
    int totalTokens = 0;
    int englishHits = 0;
    int foreignLatinHits = 0;

    for (final String line in sample) {
      for (final int rune in line.runes) {
        if ((rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122)) {
          asciiLetters += 1;
        } else if (rune > 127 &&
            !(rune >= 0x2000 && rune <= 0x206F) &&
            rune != 0x00A0) {
          // Count non-ASCII alphabetic/script characters excluding smart quotes/dashes.
          if (rune >= 0x00C0) {
            nonAsciiLetters += 1;
          }
        }
      }

      final List<String> tokens = line
          .toLowerCase()
          .replaceAll("'", '')
          .split(RegExp(r'[^a-z0-9]+'))
          .where((String t) => t.isNotEmpty)
          .toList(growable: false);
      for (final String token in tokens) {
        totalTokens += 1;
        if (_englishIndicators.contains(token)) {
          englishHits += 1;
        }
        if (_nonEnglishLatinIndicators.contains(token)) {
          foreignLatinHits += 1;
        }
      }
    }

    final int totalLetters = asciiLetters + nonAsciiLetters;
    if (totalLetters == 0 || (nonAsciiLetters / totalLetters) > 0.08) {
      return false;
    }
    if (foreignLatinHits > 0 && foreignLatinHits >= englishHits) {
      return false;
    }
    return englishHits >= 3 ||
        (totalTokens >= 6 && (englishHits / totalTokens) >= 0.14);
  }

  /// Translates or romanizes [lines] cleanly line-by-line into [targetLang]
  /// with exact 1-to-1 index preservation, cached in RAM with offline fallback.
  Future<List<String>> translateOrRomanizeLines(
    List<String> lines, {
    String targetLang = 'en',
  }) async {
    if (lines.isEmpty) {
      return const <String>[];
    }
    final String joinedKeyInput = lines.join('\n');
    final String key =
        '$targetLang::${joinedKeyInput.hashCode}::${joinedKeyInput.length}::${lines.length}';
    final List<String>? cached = _translationCache[key];
    if (cached != null && cached.length == lines.length) {
      return cached;
    }

    const int chunkSize = 12;
    final List<String> resolved = List<String>.of(lines, growable: false);
    final RegExp markerPattern = RegExp(r'\[\[(\d+)\]\]\s*');
    final http.Client client = _acquireClient();

    try {
      for (int start = 0; start < lines.length; start += chunkSize) {
        final int end = (start + chunkSize) > lines.length
            ? lines.length
            : start + chunkSize;
        final StringBuffer batchBuf = StringBuffer();
        for (int i = start; i < end; i++) {
          if (i > start) {
            batchBuf.write('\n');
          }
          batchBuf.write('[[$i]] ${lines[i]}');
        }
        final Uri uri = Uri.https(
          'translate.googleapis.com',
          '/translate_a/single',
          <String, String>{
            'client': 'gtx',
            'sl': 'auto',
            'tl': targetLang,
            'dt': 't',
            'q': batchBuf.toString(),
          },
        );
        final http.Response response = await client
            .get(
              uri,
              headers: const <String, String>{'Accept': 'application/json'},
            )
            .timeout(const Duration(seconds: 6));
        if (response.statusCode != 200) {
          continue;
        }
        final Object? decoded = await decodeJsonPayload(
          utf8.decode(response.bodyBytes, allowMalformed: true),
        );
        if (decoded is! List<dynamic> || decoded.isEmpty) {
          continue;
        }
        final Object? sentencesRaw = decoded[0];
        if (sentencesRaw is! List<dynamic>) {
          continue;
        }
        final StringBuffer buffer = StringBuffer();
        for (final Object? s in sentencesRaw) {
          if (s is List<dynamic> && s.isNotEmpty && s[0] is String) {
            buffer.write(s[0] as String);
          }
        }
        final String translatedBlock = buffer.toString().trim();
        if (translatedBlock.isEmpty) {
          continue;
        }

        final List<RegExpMatch> matches = markerPattern
            .allMatches(translatedBlock)
            .toList(growable: false);
        if (matches.isNotEmpty) {
          for (int m = 0; m < matches.length; m++) {
            final int? idx = int.tryParse(matches[m].group(1) ?? '');
            if (idx == null || idx < start || idx >= end) {
              continue;
            }
            final int textStart = matches[m].end;
            final int textEnd = (m + 1 < matches.length)
                ? matches[m + 1].start
                : translatedBlock.length;
            final String piece = translatedBlock
                .substring(textStart, textEnd)
                .replaceAll(RegExp(r'\s*\n+\s*'), ' ')
                .trim();
            if (piece.isNotEmpty) {
              resolved[idx] = piece;
            }
          }
        } else {
          // Fallback if response omitted `[[idx]]` markers (e.g., plain mocks).
          final List<String> split = translatedBlock.split('\n');
          for (int offset = 0; offset < (end - start); offset++) {
            if (offset < split.length) {
              final String cleanLine = split[offset]
                  .replaceFirst(markerPattern, '')
                  .trim();
              if (cleanLine.isNotEmpty) {
                resolved[start + offset] = cleanLine;
              }
            }
          }
        }
      }

      while (_translationCache.length >= 24) {
        _translationCache.remove(_translationCache.keys.first);
      }
      _translationCache[key] = List<String>.unmodifiable(resolved);
      return _translationCache[key]!;
    } catch (_) {
      // Fallback to original lines quietly if translation API is unreachable.
    } finally {
      _releaseClient(client);
    }
    return lines;
  }

  http.Client _acquireClient() => SharedHttpClientPool.instance.acquire(
    customFactory: _customClientFactory,
  );

  void _releaseClient(http.Client client) => SharedHttpClientPool.instance
      .release(client, customFactory: _customClientFactory);

  void close() {
    _cache.clear();
  }
}
