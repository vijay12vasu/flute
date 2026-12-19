import 'package:flutter_test/flutter_test.dart';

import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';

class _PlaylistGateway implements YouTubeCatalogGateway {
  final List<YouTubeCatalogEntry> entries = List<YouTubeCatalogEntry>.generate(
    125,
    (int index) => YouTubeCatalogEntry(
      videoId: 'track-$index',
      title: 'Song $index',
      author: 'Artist $index',
      duration: const Duration(minutes: 3),
    ),
  );

  @override
  Future<({String title, List<YouTubeCatalogEntry> entries})> getPlaylist(
    String playlistId,
  ) async => (title: 'Long Playlist', entries: entries);

  @override
  Future<YouTubeCatalogEntry> getVideo(String videoId) async => entries.first;

  @override
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  }) async => (entries: const <YouTubeCatalogEntry>[], hasMore: false);
}

void main() {
  test('YouTube playlist import preserves every item past 100', () async {
    final YouTubeOnlineMusicProvider provider = YouTubeOnlineMusicProvider(
      gateway: _PlaylistGateway(),
    );

    final OnlinePlaylistImportResult result = await provider.importPlaylist(
      Uri.parse('https://www.youtube.com/playlist?list=long-playlist'),
    );

    expect(result.tracks, hasLength(125));
    expect(result.tracks.first.title, 'Song 0');
    expect(result.tracks.last.title, 'Song 124');
  });
}
