import 'dart:convert';

import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/playback_snapshot.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/features/player/presentation/lyrics_panel.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _InMemorySecureStorage implements SecureStorageService {
  final Map<String, String> values = <String, String>{};

  @override
  Future<void> clearAll() async => values.clear();

  @override
  Future<void> delete({required String key}) async => values.remove(key);

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }
}

class _FakePlaybackController extends PlaybackController {
  _FakePlaybackController(this._initialSnapshot);

  final FlutePlaybackSnapshot _initialSnapshot;
  final List<Duration> seekCalls = <Duration>[];

  @override
  FlutePlaybackSnapshot build() => _initialSnapshot;

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    state = state.copyWith(position: position);
  }

  @override
  Future<void> togglePlayPause() async {}
}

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

  test(
    'strictly picks closer synced candidate within ±3s over earlier farther list entries',
    () async {
      final MockClient mockHttp = MockClient((http.Request request) async {
        if (request.url.host == 'lrclib.net' && request.url.path == '/api/get') {
          return http.Response('Not found', 404);
        }
        if (request.url.host == 'lrclib.net' &&
            request.url.path == '/api/search') {
          return http.Response(
            jsonEncode(<Object?>[
              <String, Object?>{
                'trackName': 'Pasoori',
                'artistName': 'Ali Sethi',
                'duration': 224, // +4s off, earlier in list + full overlap
                'syncedLyrics': '[00:05.00]Off by 4s line',
              },
              <String, Object?>{
                'trackName': 'Pasoori',
                'artistName': 'Ali Sethi & Shae Gill',
                'duration': 220, // exact 0s match within ±3s
                'syncedLyrics': '[00:05.00]Exact synced line',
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
        title: 'Pasoori',
        artist: 'Ali Sethi',
        duration: const Duration(seconds: 220),
      );

      expect(result.hasSynced, isTrue);
      expect(result.syncedLines.single.text, 'Exact synced line');
    },
  );

  test(
    'resolveEffectiveLyricsDurationMs refreshes when metadata is missing or differs by >2s',
    () {
      const PlayableTrack zeroMetaTrack = PlayableTrack(
        trackId: 1,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:yt:abc',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 0,
      );
      expect(
        resolveEffectiveLyricsDurationMs(
          track: zeroMetaTrack,
          loadedDuration: null,
          isCurrentTrack: true,
        ),
        isNull,
      );
      expect(
        resolveEffectiveLyricsDurationMs(
          track: zeroMetaTrack,
          loadedDuration: const Duration(milliseconds: 230400),
          isCurrentTrack: true,
        ),
        230000,
      );

      const PlayableTrack staleMetaTrack = PlayableTrack(
        trackId: 2,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:yt:def',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 210000,
      );
      expect(
        resolveEffectiveLyricsDurationMs(
          track: staleMetaTrack,
          loadedDuration: const Duration(milliseconds: 211200),
          isCurrentTrack: true,
        ),
        210000,
      );
      expect(
        resolveEffectiveLyricsDurationMs(
          track: staleMetaTrack,
          loadedDuration: const Duration(milliseconds: 225400),
          isCurrentTrack: true,
        ),
        225000,
      );
    },
  );

  testWidgets(
    'FullScreenCinematicLyricsView sync offset nudge (-0.5s / +0.5s / Reset) shifts lines, adjusts tap-to-seek, and persists per song on 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const PlayableTrack track = PlayableTrack(
        trackId: 10,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:jio:10',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
      );

      final MockClient mockHttp = MockClient((http.Request request) async {
        if (request.url.host == 'lrclib.net' && request.url.path == '/api/get') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Blinding Lights',
              'artistName': 'The Weeknd',
              'duration': 200,
              'syncedLyrics':
                  '[00:05.00]First verse line\n'
                  '[00:10.00]Second chorus line\n'
                  '[00:15.00]Third bridge line',
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final _InMemorySecureStorage storage = _InMemorySecureStorage();
      final LrclibLyricsService lyricsService = LrclibLyricsService(
        httpClientFactory: () => mockHttp,
      );

      final _FakePlaybackController controller = _FakePlaybackController(
        const FlutePlaybackSnapshot(
          currentTrack: track,
          position: Duration(seconds: 9),
          duration: Duration(seconds: 200),
          isPlaying: true,
          processingState: FluteProcessingState.ready,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            secureStorageServiceProvider.overrideWithValue(storage),
            lrclibLyricsServiceProvider.overrideWithValue(lyricsService),
            playbackControllerProvider.overrideWith(() => controller),
          ],
          child: const MaterialApp(
            home: FullScreenCinematicLyricsView(initialTrack: track),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // At 9.0s with 0.0s offset, line 1 (5s) is active; -0.5s/+0.5s hidden initially.
      expect(find.text('Sync'), findsOneWidget);
      expect(find.text('-0.5s'), findsNothing);
      final TextStyle initialSecondStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('Second chorus line'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(initialSecondStyle.fontSize, 22);

      // Reveal sync nudge controls and nudge +0.5s twice -> +1.0s
      await tester.tap(find.byKey(const ValueKey<String>('lyrics-sync-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('lyrics-sync-nudge-bar')),
        findsOneWidget,
      );
      expect(find.text('0.0s'), findsOneWidget);

      await tester.tap(find.text('+0.5s').last);
      await tester.pump();
      await tester.tap(find.text('+0.5s').last);
      await tester.pumpAndSettle();

      // Offset shifts 9.0s + 1.0s = 10.0s -> "Second chorus line" becomes active (27px)
      expect(find.text('+1.0s'), findsOneWidget);
      final TextStyle shiftedSecondStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('Second chorus line'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(shiftedSecondStyle.fontSize, 27);

      // Tap-to-seek on Third bridge line (15.0s) adjusts for +1.0s offset -> seeks 14.0s
      await tester.tap(find.text('Third bridge line'));
      await tester.pump();
      expect(controller.seekCalls, contains(const Duration(seconds: 14)));

      // Offset persisted cleanly in storage under song key
      final String songKey = lyricsSongSyncKey(
        title: track.title,
        artist: track.artist,
      );
      final Map<String, Object?> persisted =
          jsonDecode(storage.values['flute_lyrics_sync_offsets_v1']!)
              as Map<String, Object?>;
      expect(persisted[songKey], 1000);

      // Rebuild fresh ProviderScope with same storage -> restores +1.0s automatically
      final _FakePlaybackController controller2 = _FakePlaybackController(
        const FlutePlaybackSnapshot(
          currentTrack: track,
          position: Duration(seconds: 9),
          duration: Duration(seconds: 200),
          isPlaying: true,
          processingState: FluteProcessingState.ready,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('reopened-lyrics-scope'),
          overrides: [
            secureStorageServiceProvider.overrideWithValue(storage),
            lrclibLyricsServiceProvider.overrideWithValue(lyricsService),
            playbackControllerProvider.overrideWith(() => controller2),
          ],
          child: const MaterialApp(
            home: FullScreenCinematicLyricsView(initialTrack: track),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sync +1.0s'), findsOneWidget);
      final TextStyle restoredSecondStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('Second chorus line'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(restoredSecondStyle.fontSize, 27);

      // Nudge bar Reset restores 0.0s
      await tester.tap(find.byKey(const ValueKey<String>('lyrics-sync-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.text('0.0s'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
