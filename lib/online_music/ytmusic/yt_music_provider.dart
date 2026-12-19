import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../online_music_models.dart';
import '../shared_http_client.dart';
import '../../core/utils/background_json.dart';

/// Stateless YouTube Music InnerTube (`WEB_REMIX`) search, live autocomplete,
/// spell-correction (`"Did you mean"`), and trending charts provider.
///
/// Strictly isolated inside `lib/online_music/ytmusic/`. Never exposed by name
/// in the UI.
class YtMusicProvider {
  /// Creates a [YtMusicProvider].
  YtMusicProvider({http.Client Function()? httpClientFactory})
    : _customClientFactory = httpClientFactory;

  static const String _clientName = 'WEB_REMIX';
  static const String _clientVersion = '1.20241127.01.00';

  /// InnerTube search parameter restricting entities strictly to official Songs.
  static const String songsFilterParam = 'EgWKAQIIAWoMEAMQBBAJEAoQBRAV';

  static final Uri _searchUri = Uri.parse(
    'https://music.youtube.com/youtubei/v1/search?prettyPrint=false',
  );
  static final Uri _suggestUri = Uri.parse(
    'https://music.youtube.com/youtubei/v1/music/get_search_suggestions?prettyPrint=false',
  );
  static final Uri _browseUri = Uri.parse(
    'https://music.youtube.com/youtubei/v1/browse?prettyPrint=false',
  );

  static const Map<String, String> _headers = <String, String>{
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    'Origin': 'https://music.youtube.com',
    'Referer': 'https://music.youtube.com/',
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
  };

  final http.Client Function()? _customClientFactory;

  Map<String, Object?> _buildContext() => const <String, Object?>{
    'client': <String, Object?>{
      'clientName': _clientName,
      'clientVersion': _clientVersion,
      'hl': 'en',
      'gl': 'IN',
    },
  };

  /// Searches YouTube Music songs and extracts optional spell corrections.
  Future<({List<OnlineTrackResult> tracks, String? correctedQuery})>
  searchSongs(String query, {bool songsOnlyFilter = true}) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const (tracks: <OnlineTrackResult>[], correctedQuery: null);
    }

    final Map<String, Object?> body = <String, Object?>{
      'context': _buildContext(),
      'query': trimmed,
      if (songsOnlyFilter) 'params': songsFilterParam,
    };

    final Map<String, dynamic>? json = await _postJson(_searchUri, body);
    if (json == null) {
      return const (tracks: <OnlineTrackResult>[], correctedQuery: null);
    }

    return parseSearchPayload(json);
  }

  /// Fetches live autocomplete predictions + optional `"Did you mean"` fix.
  Future<OnlineSuggestionBundle> fetchSuggestions(String query) async {
    final String trimmed = query.trim();
    if (trimmed.length < 2) {
      return OnlineSuggestionBundle.empty;
    }

    final Map<String, Object?> body = <String, Object?>{
      'context': _buildContext(),
      'input': trimmed,
    };

    final Map<String, dynamic>? json = await _postJson(_suggestUri, body);
    if (json == null) {
      return OnlineSuggestionBundle.empty;
    }

    return parseSuggestionsPayload(json);
  }

  /// Fetches Trending / Top Charts tracks for empty Search discovery.
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async {
    final Map<String, Object?> body = <String, Object?>{
      'context': _buildContext(),
      'browseId': 'FEmusic_charts',
    };

    final Map<String, dynamic>? json = await _postJson(_browseUri, body);
    if (json == null) {
      return const <OnlineTrackResult>[];
    }

    final List<OnlineTrackResult> found = <OnlineTrackResult>[];
    _collectResponsiveItems(json, found);
    if (found.isEmpty) {
      return const <OnlineTrackResult>[];
    }
    return List<OnlineTrackResult>.unmodifiable(found.take(limit));
  }

  /// Parses an InnerTube `music/search` JSON response cleanly (exposed for unit tests).
  static ({List<OnlineTrackResult> tracks, String? correctedQuery})
  parseSearchPayload(Map<String, dynamic> root) {
    final List<OnlineTrackResult> tracks = <OnlineTrackResult>[];
    final String? corrected = _extractCorrectedQuery(root);
    _collectResponsiveItems(root, tracks);
    return (
      tracks: List<OnlineTrackResult>.unmodifiable(tracks),
      correctedQuery: corrected,
    );
  }

  /// Parses an InnerTube `music/get_search_suggestions` JSON response cleanly.
  static OnlineSuggestionBundle parseSuggestionsPayload(
    Map<String, dynamic> root,
  ) {
    final List<String> suggestions = <String>[];
    final Set<String> seen = <String>{};

    void addPhrase(String raw) {
      final String clean = raw.trim();
      if (clean.isEmpty) {
        return;
      }
      final String key = clean.toLowerCase();
      if (seen.add(key)) {
        suggestions.add(clean);
      }
    }

    void walk(Object? node) {
      if (node is Map<String, dynamic>) {
        final Object? searchSug = node['searchSuggestionRenderer'];
        if (searchSug is Map<String, dynamic>) {
          final String text = _readRunsText(searchSug['suggestion']);
          addPhrase(text);
        }
        final Object? responsive = node['musicResponsiveListItemRenderer'];
        if (responsive is Map<String, dynamic>) {
          final OnlineTrackResult? parsed = _parseResponsiveItem(responsive);
          if (parsed != null) {
            final String phrase = (parsed.artist?.trim().isNotEmpty ?? false)
                ? '${parsed.title} ${parsed.artist}'
                : parsed.title;
            addPhrase(phrase);
          }
        }
        for (final Object? child in node.values) {
          walk(child);
        }
      } else if (node is List<dynamic>) {
        for (final Object? item in node) {
          walk(item);
        }
      }
    }

    walk(root['contents']);
    return OnlineSuggestionBundle(
      suggestions: List<String>.unmodifiable(suggestions.take(8)),
      correctedQuery: _extractCorrectedQuery(root),
    );
  }

  Future<Map<String, dynamic>?> _postJson(
    Uri uri,
    Map<String, Object?> payload,
  ) async {
    final http.Client client = SharedHttpClientPool.instance.acquire(
      customFactory: _customClientFactory,
    );
    try {
      final http.Response response = await client.post(
        uri,
        headers: _headers,
        body: jsonEncode(payload),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final Object? decoded = await decodeJsonPayload(
        utf8.decode(response.bodyBytes),
      );
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      SharedHttpClientPool.instance.release(
        client,
        customFactory: _customClientFactory,
      );
    }
  }

  static String? _extractCorrectedQuery(Map<String, dynamic> root) {
    String? found;
    void walk(Object? node) {
      if (found != null) {
        return;
      }
      if (node is Map<String, dynamic>) {
        final Object? didYouMean = node['didYouMeanRenderer'];
        if (didYouMean is Map<String, dynamic>) {
          final String text = _readRunsText(didYouMean['correctedQuery']);
          if (text.trim().isNotEmpty) {
            found = text.trim();
            return;
          }
        }
        final Object? showing = node['showingResultsForRenderer'];
        if (showing is Map<String, dynamic>) {
          final String text = _readRunsText(showing['correctedQuery']);
          if (text.trim().isNotEmpty) {
            found = text.trim();
            return;
          }
        }
        for (final Object? child in node.values) {
          walk(child);
        }
      } else if (node is List<dynamic>) {
        for (final Object? item in node) {
          walk(item);
        }
      }
    }

    walk(root);
    return found;
  }

  static void _collectResponsiveItems(
    Object? node,
    List<OnlineTrackResult> out,
  ) {
    if (node is Map<String, dynamic>) {
      final Object? item = node['musicResponsiveListItemRenderer'];
      if (item is Map<String, dynamic>) {
        final OnlineTrackResult? parsed = _parseResponsiveItem(item);
        if (parsed != null) {
          out.add(parsed);
        }
        return;
      }
      final Object? twoRow = node['musicTwoRowItemRenderer'];
      if (twoRow is Map<String, dynamic>) {
        final OnlineTrackResult? parsed = _parseTwoRowItem(twoRow);
        if (parsed != null) {
          out.add(parsed);
        }
        return;
      }
      for (final Object? child in node.values) {
        _collectResponsiveItems(child, out);
      }
    } else if (node is List<dynamic>) {
      for (final Object? element in node) {
        _collectResponsiveItems(element, out);
      }
    }
  }

  static OnlineTrackResult? _parseResponsiveItem(Map<String, dynamic> item) {
    final String? videoId = _extractVideoId(item);
    if (videoId == null || videoId.isEmpty) {
      return null;
    }

    final List<dynamic>? flexColumns = item['flexColumns'] as List<dynamic>?;
    if (flexColumns == null || flexColumns.isEmpty) {
      return null;
    }

    final String title = _readFlexColumnText(flexColumns[0]).trim();
    if (title.isEmpty) {
      return null;
    }

    String? artist;
    String? album;
    int? durationMs;

    if (flexColumns.length > 1) {
      final List<dynamic>? runs = _readFlexColumnRuns(flexColumns[1]);
      if (runs != null) {
        final List<String> metadataParts = <String>[];
        for (final Map<String, dynamic> run
            in runs.whereType<Map<String, dynamic>>()) {
          final String text = (run['text'] as String?)?.trim() ?? '';
          if (text.isEmpty || text == '•' || text == '·' || text == '&') {
            continue;
          }
          final int? parsedDuration = _parseDurationMs(text);
          if (parsedDuration != null) {
            durationMs = parsedDuration;
            continue;
          }
          if (_isTypeLabel(text)) {
            continue;
          }
          final String? browseId = _extractBrowseId(run);
          if (browseId != null && browseId.startsWith('MPREb_')) {
            album ??= text;
            continue;
          }
          if (browseId != null && browseId.startsWith('UC')) {
            artist = artist == null ? text : '$artist, $text';
            continue;
          }
          metadataParts.add(text);
        }
        artist ??= metadataParts.isNotEmpty ? metadataParts.first : null;
        if (album == null && metadataParts.length >= 2) {
          album = metadataParts[1];
        }
      }
    }

    if (durationMs != null &&
        (durationMs < 30000 || durationMs > 20 * 60 * 1000)) {
      return null;
    }

    final String? artwork = _extractBestThumbnail(item['thumbnail']);

    return OnlineTrackResult(
      providerId: OnlineSourceProviders.ytMusic,
      remoteId: videoId,
      title: title,
      encryptedMediaUrl: 'https://www.youtube.com/watch?v=$videoId',
      durationMs: durationMs,
      artist: artist,
      album: album,
      artworkUrl: artwork,
    );
  }

  static OnlineTrackResult? _parseTwoRowItem(Map<String, dynamic> item) {
    final Object? nav = item['navigationEndpoint'];
    String? videoId;
    if (nav is Map<String, dynamic>) {
      final Object? watch = nav['watchEndpoint'];
      if (watch is Map<String, dynamic>) {
        videoId = watch['videoId'] as String?;
      }
    }
    if (videoId == null || videoId.isEmpty) {
      return null;
    }

    final String title = _readRunsText(item['title']).trim();
    if (title.isEmpty) {
      return null;
    }
    final String subtitle = _readRunsText(item['subtitle']).trim();
    final String artist = subtitle
        .split('•')
        .map((String s) => s.trim())
        .firstWhere(
          (String s) => s.isNotEmpty && !_isTypeLabel(s),
          orElse: () => '',
        );

    return OnlineTrackResult(
      providerId: OnlineSourceProviders.ytMusic,
      remoteId: videoId,
      title: title,
      encryptedMediaUrl: 'https://www.youtube.com/watch?v=$videoId',
      artist: artist.isNotEmpty ? artist : null,
      artworkUrl: _extractBestThumbnail(item['thumbnailRenderer']),
    );
  }

  static String? _extractVideoId(Map<String, dynamic> item) {
    final Object? playlistData = item['playlistItemData'];
    if (playlistData is Map<String, dynamic>) {
      final String? id = playlistData['videoId'] as String?;
      if (id != null && id.isNotEmpty) {
        return id;
      }
    }
    final Object? overlay = item['overlay'];
    if (overlay is Map<String, dynamic>) {
      final Object? thumbOverlay = overlay['musicItemThumbnailOverlayRenderer'];
      if (thumbOverlay is Map<String, dynamic>) {
        final Object? content = thumbOverlay['content'];
        if (content is Map<String, dynamic>) {
          final Object? btn = content['musicPlayButtonRenderer'];
          if (btn is Map<String, dynamic>) {
            final Object? nav = btn['playNavigationEndpoint'];
            if (nav is Map<String, dynamic>) {
              final Object? watch = nav['watchEndpoint'];
              if (watch is Map<String, dynamic>) {
                return watch['videoId'] as String?;
              }
            }
          }
        }
      }
    }
    return null;
  }

  static String? _extractBrowseId(Map<String, dynamic> run) {
    final Object? nav = run['navigationEndpoint'];
    if (nav is Map<String, dynamic>) {
      final Object? browse = nav['browseEndpoint'];
      if (browse is Map<String, dynamic>) {
        return browse['browseId'] as String?;
      }
    }
    return null;
  }

  static String _readFlexColumnText(Object? column) {
    final List<dynamic>? runs = _readFlexColumnRuns(column);
    if (runs == null) {
      return '';
    }
    return runs
        .whereType<Map<String, dynamic>>()
        .map((Map<String, dynamic> r) => (r['text'] as String?) ?? '')
        .join();
  }

  static List<dynamic>? _readFlexColumnRuns(Object? column) {
    if (column is! Map<String, dynamic>) {
      return null;
    }
    final Object? renderer =
        column['musicResponsiveListItemFlexColumnRenderer'];
    if (renderer is! Map<String, dynamic>) {
      return null;
    }
    final Object? text = renderer['text'];
    if (text is! Map<String, dynamic>) {
      return null;
    }
    return text['runs'] as List<dynamic>?;
  }

  static String _readRunsText(Object? textObj) {
    if (textObj is! Map<String, dynamic>) {
      return '';
    }
    final List<dynamic>? runs = textObj['runs'] as List<dynamic>?;
    if (runs == null) {
      return (textObj['simpleText'] as String?) ?? '';
    }
    return runs
        .whereType<Map<String, dynamic>>()
        .map((Map<String, dynamic> r) => (r['text'] as String?) ?? '')
        .join();
  }

  static String? _extractBestThumbnail(Object? thumbnailWrapper) {
    if (thumbnailWrapper is! Map<String, dynamic>) {
      return null;
    }
    final Object? renderer =
        thumbnailWrapper['musicThumbnailRenderer'] ?? thumbnailWrapper;
    if (renderer is! Map<String, dynamic>) {
      return null;
    }
    final Object? thumbObj = renderer['thumbnail'];
    if (thumbObj is! Map<String, dynamic>) {
      return null;
    }
    final List<dynamic>? list = thumbObj['thumbnails'] as List<dynamic>?;
    if (list == null || list.isEmpty) {
      return null;
    }
    final Object? last = list.last;
    if (last is! Map<String, dynamic>) {
      return null;
    }
    final String rawUrl = (last['url'] as String?)?.trim() ?? '';
    if (rawUrl.isEmpty) {
      return null;
    }
    String url = rawUrl;
    if (url.startsWith('//')) {
      url = 'https:$url';
    } else if (url.startsWith('http://')) {
      url = 'https://${url.substring(7)}';
    }
    return url.replaceAll(RegExp(r'=w\d+-h\d+[^&]*'), '=w544-h544-l90-rj');
  }

  static int? _parseDurationMs(String text) {
    final Match? match = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{2})$')
        .firstMatch(text.trim());
    if (match == null) {
      return null;
    }
    final int hours = int.tryParse(match.group(1) ?? '0') ?? 0;
    final int minutes = int.tryParse(match.group(2) ?? '0') ?? 0;
    final int seconds = int.tryParse(match.group(3) ?? '0') ?? 0;
    return ((hours * 3600) + (minutes * 60) + seconds) * 1000;
  }

  static bool _isTypeLabel(String text) {
    final String lower = text.toLowerCase();
    return lower == 'song' ||
        lower == 'video' ||
        lower == 'single' ||
        lower == 'ep' ||
        lower == 'album' ||
        lower.contains('plays') ||
        lower.contains('views');
  }
}
