import 'dart:convert';

import 'package:flute/core/database/playlist_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pasted and Spotify embed playlist parsers keep every track past 50', () {
    final String raw = List<String>.generate(
      125,
      (int i) => '${i + 1}. Song ${i + 1} - Artist',
    ).join('\n');

    final List<String> pasted = PlaylistImportService.parseTrackListLines(raw);
    final List<Map<String, Object>> spotifyTracks =
        List<Map<String, Object>>.generate(
          125,
          (int i) => <String, Object>{
            'title': 'Song ${i + 1}',
            'subtitle': 'Artist',
          },
        );
    final String html =
        '<script id="__NEXT_DATA__">${jsonEncode(<String, Object>{
          'props': <String, Object>{
            'pageProps': <String, Object>{
              'playlist': <String, Object>{'name': 'Long playlist', 'trackList': spotifyTracks},
            },
          },
        })}</script>';
    final parsedSpotify = PlaylistImportService.parseSpotifyEmbedHtml(html);

    expect(pasted, hasLength(125));
    expect(parsedSpotify.title, 'Long playlist');
    expect(parsedSpotify.queries, hasLength(125));
    expect(parsedSpotify.queries.last, 'Song 125 Artist');
  });
}
