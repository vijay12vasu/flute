import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../online_music_models.dart';
import '../shared_http_client.dart';
import '../../core/utils/background_json.dart';

/// Public Deezer catalog search, popularity charts, and album tracklists
/// (`https://api.deezer.com/...`) requiring zero API keys.
///
/// Strictly isolated inside `lib/online_music/deezer/`. Never exposed by name
/// in the UI.
class DeezerMusicProvider {
  /// Creates a [DeezerMusicProvider].
  DeezerMusicProvider({http.Client Function()? httpClientFactory})
    : _customClientFactory = httpClientFactory;

  final http.Client Function()? _customClientFactory;

  /// Searches Deezer tracks for [query] returning clean metadata, popularity rank,
  /// and crisp high-res cover art.
  Future<List<OnlineTrackResult>> searchSongs(
    String query, {
    int limit = 25,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <OnlineTrackResult>[];
    }

    final Uri uri = Uri.https('api.deezer.com', '/search', <String, String>{
      'q': trimmed,
      'limit': limit.toString(),
    });
    return _fetchTrackList(uri);
  }

  /// Searches Deezer albums for [query] returning matching album IDs and titles.
  Future<List<({String id, String title, String? artist})>> searchAlbums(
    String query, {
    int limit = 2,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <({String id, String title, String? artist})>[];
    }
    final Uri uri = Uri.https(
      'api.deezer.com',
      '/search/album',
      <String, String>{'q': trimmed, 'limit': limit.toString()},
    );
    final Map<String, dynamic>? json = await _getJson(uri);
    final Object? data = json?['data'];
    if (data is! List<dynamic>) {
      return const <({String id, String title, String? artist})>[];
    }
    final List<({String id, String title, String? artist})> albums =
        <({String id, String title, String? artist})>[];
    for (final Map<String, dynamic> entry
        in data.whereType<Map<String, dynamic>>()) {
      final String id = entry['id']?.toString().trim() ?? '';
      final String title = (entry['title'] as String?)?.trim() ?? '';
      if (id.isEmpty || title.isEmpty) continue;
      final Map<String, dynamic>? artistMap =
          entry['artist'] as Map<String, dynamic>?;
      final String? artist = (artistMap?['name'] as String?)?.trim();
      albums.add((id: id, title: title, artist: artist));
      if (albums.length >= limit) break;
    }
    return albums;
  }

  /// Fetches Deezer global chart hits for empty-Search **Trending Now**.
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async {
    final Uri uri = Uri.https(
      'api.deezer.com',
      '/chart/0/tracks',
      <String, String>{'limit': limit.toString()},
    );
    return _fetchTrackList(uri);
  }

  /// Fetches tracks belonging to Deezer album [albumId].
  Future<List<OnlineTrackResult>> fetchAlbumTracks(String albumId) async {
    final String cleanId = albumId.trim();
    if (cleanId.isEmpty) {
      return const <OnlineTrackResult>[];
    }
    final Uri uri = Uri.https('api.deezer.com', '/album/$cleanId');
    final Map<String, dynamic>? json = await _getJson(uri);
    if (json == null) {
      return const <OnlineTrackResult>[];
    }
    final String? albumTitle = (json['title'] as String?)?.trim();
    final String? albumArt = _pickBestCover(json);
    final Object? tracksObj = json['tracks'];
    if (tracksObj is! Map<String, dynamic>) {
      return const <OnlineTrackResult>[];
    }
    return _parseTrackEntries(
      tracksObj['data'],
      fallbackAlbumTitle: albumTitle,
      fallbackArtworkUrl: albumArt,
      fallbackAlbumId: cleanId,
    );
  }

  Future<List<OnlineTrackResult>> _fetchTrackList(Uri uri) async {
    final Map<String, dynamic>? json = await _getJson(uri);
    if (json == null) {
      return const <OnlineTrackResult>[];
    }
    return _parseTrackEntries(json['data']);
  }

  /// Parses Deezer `data` array into normalized [OnlineTrackResult] items.
  static List<OnlineTrackResult> _parseTrackEntries(
    Object? data, {
    String? fallbackAlbumTitle,
    String? fallbackArtworkUrl,
    String? fallbackAlbumId,
  }) {
    if (data is! List<dynamic>) {
      return const <OnlineTrackResult>[];
    }

    final List<OnlineTrackResult> results = <OnlineTrackResult>[];
    for (final Map<String, dynamic> entry
        in data.whereType<Map<String, dynamic>>()) {
      final Object? idRaw = entry['id'];
      final String? id = idRaw?.toString().trim();
      final String? title = (entry['title'] as String?)?.trim();
      if (id == null || id.isEmpty || title == null || title.isEmpty) {
        continue;
      }

      final int durationSec = (entry['duration'] as num?)?.toInt() ?? 0;
      if (durationSec > 0 && durationSec < 30) {
        continue;
      }

      final Map<String, dynamic>? artistMap =
          entry['artist'] as Map<String, dynamic>?;
      final String? artistName = (artistMap?['name'] as String?)?.trim();
      final String? artistId = artistMap?['id']?.toString().trim();

      final Map<String, dynamic>? albumMap =
          entry['album'] as Map<String, dynamic>?;
      final String? albumTitle =
          (albumMap?['title'] as String?)?.trim() ?? fallbackAlbumTitle;
      final String? albumId =
          albumMap?['id']?.toString().trim() ?? fallbackAlbumId;
      final String? artworkUrl = _pickBestCover(albumMap) ?? fallbackArtworkUrl;

      final int? rank = (entry['rank'] as num?)?.toInt();
      final int? durationMs = durationSec > 0 ? durationSec * 1000 : null;
      final String cleanArtist = artistName?.trim() ?? '';

      results.add(
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: id,
          title: title,
          encryptedMediaUrl:
              'deezer::$title::$cleanArtist::${durationMs ?? ''}::$id',
          durationMs: durationMs,
          artist: cleanArtist.isNotEmpty ? cleanArtist : null,
          album: albumTitle?.isNotEmpty == true ? albumTitle : null,
          artworkUrl: artworkUrl,
          artistId: artistId,
          albumId: albumId,
          popularityRank: rank,
        ),
      );
    }

    return List<OnlineTrackResult>.unmodifiable(results);
  }

  Future<Map<String, dynamic>?> _getJson(Uri uri) async {
    final http.Client client = SharedHttpClientPool.instance.acquire(
      customFactory: _customClientFactory,
    );
    try {
      final http.Response response = await client.get(
        uri,
        headers: const <String, String>{'Accept': 'application/json'},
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

  static String? _pickBestCover(Map<String, dynamic>? map) {
    if (map == null) {
      return null;
    }
    for (final String key in const <String>[
      'cover_xl',
      'cover_big',
      'cover_medium',
      'cover',
    ]) {
      final String? raw = (map[key] as String?)?.trim();
      if (raw != null && raw.isNotEmpty) {
        return raw.startsWith('http://') ? 'https://${raw.substring(7)}' : raw;
      }
    }
    return null;
  }
}
