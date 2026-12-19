import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flute/online_music/lyrics/lrclib_lyrics_service.dart';

void main() {
  test(
    'decodes lyric response bytes as UTF-8 even without charset header',
    () async {
      const String tamilLyrics = 'தமிழ் பாடல் வரிகள்';
      final MockClient mockHttp = MockClient((http.Request request) async {
        if (request.url.path == '/api/get') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'trackName': 'Tamil Song',
                'artistName': 'Tamil Artist',
                'plainLyrics': tamilLyrics,
              }),
            ),
            200,
          );
        }
        return http.Response('Not found', 404);
      });
      final LrclibLyricsService service = LrclibLyricsService(
        httpClientFactory: () => mockHttp,
      );

      final TrackLyricsResult result = await service.fetchLyrics(
        title: 'Tamil Song',
        artist: 'Tamil Artist',
      );

      expect(result.plainLyrics, tamilLyrics);
    },
  );

  test('LrclibLyricsService parses synced LRC lines, supports search fallback, and caches in RAM', () async {
    int requestCount = 0;
    final MockClient mockHttp = MockClient((http.Request request) async {
      requestCount += 1;
      if (request.url.path == '/api/get') {
        if (request.url.queryParameters['track_name'] == 'Missing Song') {
          return http.Response('Not found', 404);
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'trackName': 'Kesariya',
            'artistName': 'Arijit Singh',
            'duration': 268,
            'syncedLyrics': '''
[00:12.50] First line glows
[00:25.00][01:10.25] Chorus repeats cleanly
''',
            'plainLyrics': 'First line glows\nChorus repeats cleanly',
          }),
          200,
        );
      }

      if (request.url.path == '/api/search') {
        if (request.url.queryParameters['q']!.contains('Missing Song')) {
          return http.Response(jsonEncode(<Object?>[]), 200);
        }
      }
      return http.Response('Not found', 404);
    });

    final LrclibLyricsService service = LrclibLyricsService(
      httpClientFactory: () => mockHttp,
    );

    final TrackLyricsResult result = await service.fetchLyrics(
      title: 'Kesariya (Official Video)',
      artist: 'Arijit Singh - Topic',
      duration: const Duration(minutes: 4, seconds: 28),
    );

    expect(result.hasSynced, isTrue);
    expect(result.syncedLines, hasLength(3));
    expect(
      result.syncedLines[0].timestamp,
      const Duration(seconds: 12, milliseconds: 500),
    );
    expect(result.syncedLines[1].text, 'Chorus repeats cleanly');
    expect(
      result.syncedLines[2].timestamp,
      const Duration(minutes: 1, seconds: 10, milliseconds: 250),
    );
    expect(result.activeLineIndexAt(const Duration(seconds: 5)), -1);
    expect(result.activeLineIndexAt(const Duration(seconds: 15)), 0);
    expect(
      result.activeLineIndexAt(const Duration(minutes: 1, seconds: 11)),
      2,
    );

    // RAM cache serves repeat call without HTTP roundtrip
    final TrackLyricsResult cached = await service.fetchLyrics(
      title: 'Kesariya',
      artist: 'Arijit Singh',
      duration: const Duration(minutes: 4, seconds: 28),
    );
    expect(cached.syncedLines, hasLength(3));
    expect(requestCount, 1);

    // Missing song falls through cleanly to unavailable
    final TrackLyricsResult missing = await service.fetchLyrics(
      title: 'Missing Song',
      artist: 'Nobody',
    );
    expect(missing.hasAnyLyrics, isFalse);
  });

  test(
    'LRC expands repeated timestamps, applies signed offset and clamps zero',
    () {
      final List<SyncedLyricLine> lines = LrclibLyricsService.parseLrcContent(
        '''
[offset:+100]
[00:24.10][01:42.50]Chorus line
[00:01.00]Opening line
''',
      );
      expect(lines, hasLength(3));
      expect(lines[0].timestamp, const Duration(seconds: 1, milliseconds: 100));
      expect(
        lines[1].timestamp,
        const Duration(seconds: 24, milliseconds: 200),
      );
      expect(lines[1].text, 'Chorus line');
      expect(
        lines[2].timestamp,
        const Duration(minutes: 1, seconds: 42, milliseconds: 600),
      );
      final List<SyncedLyricLine> negativeOffset =
          LrclibLyricsService.parseLrcContent(
            '[offset:-2000]\n[00:01.00]Clamped opening',
          );
      expect(negativeOffset.single.timestamp, Duration.zero);
    },
  );

  test('rejects LRCLIB results with a wrong title or artist', () async {
    final MockClient mockHttp = MockClient((http.Request request) async {
      if (request.url.host == 'lrclib.net' && request.url.path == '/api/get') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'trackName': 'Bright Future Song',
            'artistName': 'Someone Else',
            'plainLyrics': 'Wrong performer',
          }),
          200,
        );
      }
      if (request.url.host == 'lrclib.net' &&
          request.url.path == '/api/search') {
        return http.Response(
          jsonEncode(<Object?>[
            <String, Object?>{
              'trackName': 'Bright Shadow',
              'artistName': 'Mira',
              'plainLyrics': 'Wrong song',
            },
            <String, Object?>{
              'trackName': 'Bright Future Song',
              'artistName': 'Someone Else',
              'plainLyrics': 'Wrong performer',
            },
          ]),
          200,
        );
      }
      return http.Response('Not found', 404);
    });
    final LrclibLyricsService service = LrclibLyricsService(
      httpClientFactory: () => mockHttp,
    );
    final TrackLyricsResult result = await service.fetchLyrics(
      title: 'Bright Future Song',
      artist: 'Mira',
    );
    expect(result.hasAnyLyrics, isFalse);
  });

  test(
    'downgrades synced lyrics when duration differs by more than six seconds',
    () async {
      final MockClient mockHttp = MockClient((http.Request request) async {
        if (request.url.host == 'lrclib.net' &&
            request.url.path == '/api/get') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Same Song',
              'artistName': 'Same Artist',
              'duration': 210,
              'syncedLyrics': '[00:05.00]First line\n[00:10.00]Second line',
            }),
            200,
          );
        }
        if (request.url.host == 'lrclib.net' &&
            request.url.path == '/api/search') {
          return http.Response(
            jsonEncode(<Object?>[
              <String, Object?>{
                'trackName': 'Same Song',
                'artistName': 'Same Artist',
                'duration': 210,
                'syncedLyrics': '[00:05.00]First line\n[00:10.00]Second line',
              },
            ]),
            200,
          );
        }
        return http.Response('Not found', 404);
      });
      final LrclibLyricsService service = LrclibLyricsService(
        httpClientFactory: () => mockHttp,
      );
      final TrackLyricsResult result = await service.fetchLyrics(
        title: 'Same Song',
        artist: 'Same Artist',
        duration: const Duration(seconds: 200),
      );
      expect(result.hasSynced, isFalse);
      expect(result.isUnsynced, isTrue);
      expect(result.wasSyncedDowngraded, isTrue);
      expect(result.plainLyrics, 'First line\nSecond line');
    },
  );

  test('searches for a four-second match before keeping an exact six-second result', () async {
    final MockClient mockHttp = MockClient((http.Request request) async {
      if (request.url.host == 'lrclib.net' && request.url.path == '/api/get') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'trackName': 'Same Song',
            'artistName': 'Same Artist',
            'duration': 205,
            'syncedLyrics': '[00:05.00]Less accurate line',
          }),
          200,
        );
      }
      if (request.url.host == 'lrclib.net' &&
          request.url.path == '/api/search') {
        return http.Response(
          jsonEncode(<Object?>[
            <String, Object?>{
              'trackName': 'Same Song',
              'artistName': 'Same Artist',
              'duration': 205,
              'syncedLyrics': '[00:05.00]Less accurate line',
            },
            <String, Object?>{
              'trackName': 'Same Song Studio',
              'artistName': 'Same Artist',
              'duration': 203,
              'syncedLyrics': '[00:05.00]Closer version line',
            },
          ]),
          200,
        );
      }
      return http.Response('Not found', 404);
    });
    final LrclibLyricsService service = LrclibLyricsService(
      httpClientFactory: () => mockHttp,
    );
    final TrackLyricsResult result = await service.fetchLyrics(
      title: 'Same Song',
      artist: 'Same Artist',
      duration: const Duration(seconds: 200),
    );
    expect(result.hasSynced, isTrue);
    expect(result.syncedLines.single.text, 'Closer version line');
  });
}
