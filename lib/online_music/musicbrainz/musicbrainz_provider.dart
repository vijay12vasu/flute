import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../online_music_models.dart';
import '../shared_http_client.dart';

/// Open MusicBrainz metadata catalog fallback (`musicbrainz.org/ws/2/recording`)
/// for rare, international, or misspelled queries when mainstream catalogs are sparse.
///
/// Strictly isolated inside `lib/online_music/musicbrainz/`. Never exposed by
/// name in the UI.
class MusicBrainzProvider {
  /// Creates a [MusicBrainzProvider].
  MusicBrainzProvider({http.Client Function()? httpClientFactory})
    : _customClientFactory = httpClientFactory;

  static const Map<String, String> _headers = <String, String>{
    'Accept': 'application/json',
    'User-Agent': 'Flute/1.0 (https://flute.app)',
  };

  final http.Client Function()? _customClientFactory;

  /// Searches canonical recordings on MusicBrainz for [query].
  Future<List<OnlineTrackResult>> searchSongs(
    String query, {
    int limit = 12,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <OnlineTrackResult>[];
    }

    final Uri uri = Uri.https(
      'musicbrainz.org',
      '/ws/2/recording/',
      <String, String>{
        'query': trimmed,
        'fmt': 'json',
        'limit': limit.toString(),
      },
    );

    final http.Client client = SharedHttpClientPool.instance.acquire(
      customFactory: _customClientFactory,
    );
    try {
      final http.Response response = await client.get(uri, headers: _headers);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return const <OnlineTrackResult>[];
      }
      final Object? decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        return const <OnlineTrackResult>[];
      }
      return parseRecordingsPayload(decoded);
    } catch (_) {
      return const <OnlineTrackResult>[];
    } finally {
      SharedHttpClientPool.instance.release(
        client,
        customFactory: _customClientFactory,
      );
    }
  }

  /// Parses MusicBrainz `/ws/2/recording` JSON into [OnlineTrackResult] entries.
  static List<OnlineTrackResult> parseRecordingsPayload(
    Map<String, dynamic> root,
  ) {
    final List<dynamic>? recordings = root['recordings'] as List<dynamic>?;
    if (recordings == null || recordings.isEmpty) {
      return const <OnlineTrackResult>[];
    }

    final List<OnlineTrackResult> results = <OnlineTrackResult>[];
    for (final Map<String, dynamic> entry
        in recordings.whereType<Map<String, dynamic>>()) {
      final String? id = (entry['id'] as String?)?.trim();
      final String? title = (entry['title'] as String?)?.trim();
      if (id == null || id.isEmpty || title == null || title.isEmpty) {
        continue;
      }

      final int? lengthMs = (entry['length'] as num?)?.toInt();
      if (lengthMs != null && lengthMs > 0 && lengthMs < 30000) {
        continue;
      }

      final String? artist = _extractArtistCredit(entry['artist-credit']);
      final String? album = _extractPrimaryReleaseTitle(entry['releases']);
      final int? score = (entry['score'] as num?)?.toInt();
      final String cleanArtist = artist?.trim() ?? '';

      results.add(
        OnlineTrackResult(
          providerId: OnlineSourceProviders.musicBrainz,
          remoteId: id,
          title: title,
          encryptedMediaUrl:
              'musicbrainz::$title::$cleanArtist::${lengthMs ?? ''}::$id',
          durationMs: lengthMs,
          artist: artist,
          album: album,
          popularityRank: score != null ? score * 5000 : null,
        ),
      );
    }
    return List<OnlineTrackResult>.unmodifiable(results);
  }

  static String? _extractArtistCredit(Object? raw) {
    if (raw is! List<dynamic> || raw.isEmpty) {
      return null;
    }
    final StringBuffer buffer = StringBuffer();
    for (final Map<String, dynamic> credit
        in raw.whereType<Map<String, dynamic>>()) {
      final Map<String, dynamic>? artistMap =
          credit['artist'] as Map<String, dynamic>?;
      final String? name =
          (credit['name'] as String?) ?? (artistMap?['name'] as String?);
      if (name == null || name.trim().isEmpty) {
        continue;
      }
      buffer.write(name.trim());
      final String? joinPhrase = credit['joinphrase'] as String?;
      if (joinPhrase != null && joinPhrase.isNotEmpty) {
        buffer.write(joinPhrase);
      } else {
        buffer.write(', ');
      }
    }
    final String result = buffer.toString().trim();
    if (result.endsWith(',')) {
      return result.substring(0, result.length - 1).trim();
    }
    return result.isEmpty ? null : result;
  }

  static String? _extractPrimaryReleaseTitle(Object? raw) {
    if (raw is! List<dynamic> || raw.isEmpty) {
      return null;
    }
    for (final Map<String, dynamic> release
        in raw.whereType<Map<String, dynamic>>()) {
      final String? title = (release['title'] as String?)?.trim();
      if (title != null && title.isNotEmpty) {
        return title;
      }
    }
    return null;
  }
}
