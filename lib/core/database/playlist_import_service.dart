import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../cloud_providers/cloud_models.dart';
import '../../online_music/online_music_models.dart';
import '../../online_music/online_music_provider.dart';
import '../../online_music/shared_http_client.dart';
import '../database/app_database.dart';
import '../database/library_repository.dart';
import '../database/playlist_repository.dart';
import '../services/playlist_share_codec.dart';

/// Result returned after batch-importing a playlist URL or text track list.
@immutable
class BatchPlaylistImportResult {
  /// Creates a [BatchPlaylistImportResult].
  const BatchPlaylistImportResult({
    required this.playlist,
    required this.importedCount,
    required this.totalRequested,
    this.unmatchedLines = const <String>[],
  });

  final Playlist playlist;
  final int importedCount;
  final int totalRequested;
  final List<String> unmatchedLines;
}

/// Imports public Spotify playlists, YouTube playlists, or pasted multi-line
/// song lists into a new Flute playlist while strictly enforcing
/// `inLibrary == false` for all online-searched tracks.
class PlaylistImportService {
  /// Creates a [PlaylistImportService].
  PlaylistImportService({
    required LibraryRepository libraryRepository,
    required PlaylistRepository playlistRepository,
    required this.onlineMusic,
    this.httpClientFactory,
  }) : _libraryRepo = libraryRepository,
       _playlistRepo = playlistRepository;

  static final RegExp _spotifyPlaylistPattern = RegExp(
    r'open\.spotify\.com/(?:embed/)?playlist/([a-zA-Z0-9]+)',
    caseSensitive: false,
  );
  static final RegExp _youtubePlaylistPattern = RegExp(
    r'(?:youtube\.com|youtu\.be|music\.youtube\.com)/.*[?&]list=([a-zA-Z0-9_-]+)',
    caseSensitive: false,
  );

  final LibraryRepository _libraryRepo;
  final PlaylistRepository _playlistRepo;
  final OnlineMusicProvider onlineMusic;
  final http.Client Function()? httpClientFactory;

  /// Imports [rawInput] (Spotify URL, YouTube playlist URL, or multi-line
  /// `"Title - Artist"` list) into [cloudAccountId] as [customPlaylistName].
  Future<BatchPlaylistImportResult> importFromInput({
    required int cloudAccountId,
    required CloudProviderType cloudType,
    required String rawInput,
    String? customPlaylistName,
    void Function(int processed, int total, String currentTitle)? onProgress,
  }) async {
    final String trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      throw const OnlineMusicException(
        'Paste a playlist link or list of songs to import.',
        code: 'empty_import_input',
      );
    }

    PlaylistSharePayload? sharePayload;
    if (trimmed.startsWith(PlaylistShareCodec.prefix)) {
      sharePayload = PlaylistShareCodec.decode(trimmed);
    }

    // 1. YouTube Playlist URL
    if (sharePayload == null && _youtubePlaylistPattern.hasMatch(trimmed)) {
      final PastedLinkResolution resolved = await onlineMusic.resolvePastedLink(
        trimmed,
      );
      if (resolved is PastedPlaylistLink) {
        final String playlistTitle =
            customPlaylistName?.trim().isNotEmpty == true
            ? customPlaylistName!.trim()
            : resolved.playlist.playlistTitle;
        final List<OnlineTrackResult> items = resolved.playlist.tracks;
        final List<Track?> orderedTracks = List<Track?>.filled(
          items.length,
          null,
        );
        int next = 0;
        int processed = 0;
        Future<void> saveWorker() async {
          while (true) {
            final int index = next++;
            if (index >= items.length) return;
            orderedTracks[index] = await _libraryRepo.addOnlineTrack(
              cloudAccountId: cloudAccountId,
              cloudType: cloudType,
              track: items[index],
              inLibrary: false,
            );
            processed++;
            onProgress?.call(processed, items.length, items[index].title);
          }
        }

        await Future.wait(
          List<Future<void>>.generate(
            4 < items.length ? 4 : items.length,
            (_) => saveWorker(),
          ),
        );
        final List<Track> savedTracks = orderedTracks
            .whereType<Track>()
            .toList();
        final Playlist created = await _playlistRepo.createPlaylistWithTracks(
          name: playlistTitle,
          tracks: savedTracks,
          cloudType: cloudType,
        );
        return BatchPlaylistImportResult(
          playlist: created,
          importedCount: savedTracks.length,
          totalRequested: items.length,
        );
      }
    }

    // 2. Public Spotify Playlist URL (via public embed JSON — zero API key)
    final Match? spotifyMatch = _spotifyPlaylistPattern.firstMatch(trimmed);
    String derivedTitle = customPlaylistName?.trim() ?? '';
    List<String> queries = const <String>[];

    if (sharePayload != null) {
      if (derivedTitle.isEmpty) derivedTitle = sharePayload.name;
      queries = sharePayload.tracks
          .map(
            (entry) => <String>[
              entry.title,
              entry.artist ?? '',
            ].where((part) => part.trim().isNotEmpty).join(' '),
          )
          .toList(growable: false);
    } else if (spotifyMatch != null) {
      final String spotifyId = spotifyMatch.group(1)!;
      final parsedSpotify = await fetchPublicSpotifyPlaylistTracks(spotifyId);
      if (derivedTitle.isEmpty && parsedSpotify.title.isNotEmpty) {
        derivedTitle = parsedSpotify.title;
      }
      queries = parsedSpotify.queries;
    } else {
      queries = parseTrackListLines(trimmed);
    }

    if (queries.isEmpty) {
      throw const OnlineMusicException(
        'Could not extract tracks from that playlist link or list.',
        code: 'empty_playlist_import',
      );
    }

    if (derivedTitle.isEmpty) {
      derivedTitle = 'Imported Playlist';
    }

    final List<Track?> orderedTracks = List<Track?>.filled(
      queries.length,
      null,
    );
    final List<String> unmatched = <String>[];
    final Set<int> seenTrackIds = <int>{};
    final List<String?> unmatchedByIndex = List<String?>.filled(
      queries.length,
      null,
    );
    int nextQuery = 0;
    int processed = 0;
    Future<void> resolveWorker() async {
      while (true) {
        final int i = nextQuery++;
        if (i >= queries.length) return;
        final String q = queries[i];
        try {
          final OnlineSearchPage page = await onlineMusic.searchSongs(
            q,
            limit: 5,
          );
          if (page.items.isNotEmpty) {
            final Track saved = await _libraryRepo.addOnlineTrack(
              cloudAccountId: cloudAccountId,
              cloudType: cloudType,
              track: page.items.first,
              inLibrary: false,
            );
            orderedTracks[i] = saved;
          } else {
            unmatchedByIndex[i] = q;
          }
        } catch (_) {
          unmatchedByIndex[i] = q;
        } finally {
          processed++;
          onProgress?.call(processed, queries.length, q);
        }
      }
    }

    await Future.wait(
      List<Future<void>>.generate(
        5 < queries.length ? 5 : queries.length,
        (_) => resolveWorker(),
      ),
    );
    final List<Track> resolvedTracks = <Track>[];
    for (final Track? track in orderedTracks) {
      if (track != null && seenTrackIds.add(track.id)) {
        resolvedTracks.add(track);
      }
    }
    unmatched.addAll(unmatchedByIndex.whereType<String>());

    if (resolvedTracks.isEmpty) {
      throw const OnlineMusicException(
        'None of the songs in that list could be matched online.',
        code: 'no_import_matches',
      );
    }

    final Playlist created = await _playlistRepo.createPlaylistWithTracks(
      name: derivedTitle,
      tracks: resolvedTracks,
      cloudType: cloudType,
    );
    return BatchPlaylistImportResult(
      playlist: created,
      importedCount: resolvedTracks.length,
      totalRequested: queries.length,
      unmatchedLines: List<String>.unmodifiable(unmatched),
    );
  }

  /// Splits multi-line song lists (optionally numbered like `1. Song - Artist`)
  /// into clean query strings.
  static List<String> parseTrackListLines(String raw) {
    final List<String> out = <String>[];
    for (final String line in raw.split(RegExp(r'\r?\n'))) {
      final String cleaned = line
          .trim()
          .replaceFirst(RegExp(r'^\d{1,3}[\.\)\-\s]+'), '')
          .replaceAll('–', ' ')
          .replaceAll('—', ' ')
          .replaceAll(' - ', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (cleaned.length >= 2) {
        out.add(cleaned);
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Parses track titles & artists from Spotify's public embed HTML `__NEXT_DATA__`.
  static ({String title, List<String> queries}) parseSpotifyEmbedHtml(
    String html,
  ) {
    final Match? nextDataMatch = RegExp(
      r'<script[^>]*id="__NEXT_DATA__"[^>]*>(.*?)</script>',
      dotAll: true,
    ).firstMatch(html);
    if (nextDataMatch == null) {
      return const (title: '', queries: <String>[]);
    }

    try {
      final Object? decoded = jsonDecode(nextDataMatch.group(1)!);
      if (decoded is! Map<String, dynamic>) {
        return const (title: '', queries: <String>[]);
      }
      final Map<String, dynamic>? entity = _findPlaylistEntity(decoded);
      if (entity == null) {
        return const (title: '', queries: <String>[]);
      }
      final String title =
          (entity['name'] as String?)?.trim() ??
          (entity['title'] as String?)?.trim() ??
          '';
      final List<dynamic>? trackList = entity['trackList'] as List<dynamic>?;
      if (trackList == null) {
        return (title: title, queries: const <String>[]);
      }
      final List<String> queries = <String>[];
      for (final Map<String, dynamic> t
          in trackList.whereType<Map<String, dynamic>>()) {
        final String songTitle = (t['title'] as String?)?.trim() ?? '';
        final String subtitle = (t['subtitle'] as String?)?.trim() ?? '';
        if (songTitle.isEmpty) {
          continue;
        }
        queries.add(subtitle.isNotEmpty ? '$songTitle $subtitle' : songTitle);
      }
      return (title: title, queries: List<String>.unmodifiable(queries));
    } catch (_) {
      return const (title: '', queries: <String>[]);
    }
  }

  static Map<String, dynamic>? _findPlaylistEntity(Object? node) {
    if (node is Map<String, dynamic>) {
      if (node.containsKey('trackList') && node['trackList'] is List<dynamic>) {
        return node;
      }
      for (final Object? child in node.values) {
        final Map<String, dynamic>? hit = _findPlaylistEntity(child);
        if (hit != null) {
          return hit;
        }
      }
    } else if (node is List<dynamic>) {
      for (final Object? item in node) {
        final Map<String, dynamic>? hit = _findPlaylistEntity(item);
        if (hit != null) {
          return hit;
        }
      }
    }
    return null;
  }

  @visibleForTesting
  Future<({String title, List<String> queries})>
  fetchPublicSpotifyPlaylistTracks(String playlistId) async {
    final http.Client client = SharedHttpClientPool.instance.acquire(
      customFactory: httpClientFactory,
    );
    try {
      final Uri uri = Uri.https(
        'open.spotify.com',
        '/embed/playlist/$playlistId',
      );
      final http.Response response = await client
          .get(
            uri,
            headers: const <String, String>{
              'Accept': 'text/html,application/xhtml+xml',
              'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
            },
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw const OnlineMusicException(
          'Could not read that Spotify playlist (ensure it is public).',
          code: 'spotify_import_failed',
        );
      }
      final String html = utf8.decode(response.bodyBytes, allowMalformed: true);
      final ({String title, List<String> queries}) embedded =
          parseSpotifyEmbedHtml(html);
      final Match? tokenMatch = RegExp(r'"accessToken"\s*:\s*"([^"]+)"')
          .firstMatch(html);
      if (tokenMatch == null) return embedded;

      final List<String> paged = <String>[];
      const int pageSize = 100;
      try {
        for (int offset = 0; ; offset += pageSize) {
          final Uri pageUri = Uri.https(
            'api.spotify.com',
            '/v1/playlists/$playlistId/items',
            <String, String>{'limit': '$pageSize', 'offset': '$offset'},
          );
          final http.Response page = await client
              .get(
                pageUri,
                headers: <String, String>{
                  'Authorization': 'Bearer ${tokenMatch.group(1)}',
                  'Accept': 'application/json',
                  'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
                },
              )
              .timeout(const Duration(seconds: 8));
          if (page.statusCode != 200) break;
          final Object? decoded = jsonDecode(
            utf8.decode(page.bodyBytes, allowMalformed: true),
          );
          if (decoded is! Map<String, dynamic>) break;
          final List<dynamic> items = decoded['items'] is List<dynamic>
              ? decoded['items'] as List<dynamic>
              : const <dynamic>[];
          for (final Object? item in items) {
            if (item is! Map<String, dynamic>) continue;
            final Object? trackValue = item['item'] ?? item['track'];
            if (trackValue is! Map<String, dynamic>) continue;
            final String title = (trackValue['name'] as String? ?? '').trim();
            if (title.isEmpty) continue;
            final List<dynamic> artists = trackValue['artists'] is List<dynamic>
                ? trackValue['artists'] as List<dynamic>
                : const <dynamic>[];
            final String artist = artists
                .whereType<Map<String, dynamic>>()
                .map((Map<String, dynamic> a) => a['name'] as String? ?? '')
                .where((String a) => a.trim().isNotEmpty)
                .join(' ');
            paged.add(artist.isEmpty ? title : '$title $artist');
          }
          final int total = decoded['total'] as int? ?? paged.length;
          if (items.isEmpty ||
              items.length < pageSize ||
              offset + items.length >= total) {
            break;
          }
        }
      } catch (_) {
        // The embed remains a safe partial fallback when Spotify changes its API.
        paged.clear();
      }
      return (
        title: embedded.title,
        queries: List<String>.unmodifiable(
          paged.isNotEmpty ? paged : embedded.queries,
        ),
      );
    } finally {
      SharedHttpClientPool.instance.release(
        client,
        customFactory: httpClientFactory,
      );
    }
  }
}
