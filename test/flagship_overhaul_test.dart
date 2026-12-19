import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/core/providers/theme_surface_provider.dart';
import 'package:flute/core/theme/aurora_colors.dart';
import 'package:flute/core/theme/aurora_theme.dart';
import 'package:flute/core/utils/background_json.dart';
import 'package:flute/core/widgets/online_track_artwork.dart';
import 'package:flute/core/widgets/shimmer_skeleton.dart';
import 'package:flute/core/widgets/tactile_widgets.dart';
import 'package:flute/online_music/lyrics/lrclib_lyrics_service.dart';

void main() {
  group('ProgressiveRamAudioSource', () {
    test('serves warmed seek ranges from RAM and clears on disposal', () async {
      final List<(int, int)> networkRanges = <(int, int)>[];
      final List<int> sourceBytes = List<int>.generate(32, (int i) => i);
      final ProgressiveRamAudioSource source = ProgressiveRamAudioSource(
        contentLength: sourceBytes.length,
        maxBytes: 16,
        byteStreamFactory: (int start, int end) {
          networkRanges.add((start, end));
          return Stream<List<int>>.fromIterable(<List<int>>[
            sourceBytes.sublist(start, end < start + 4 ? end : start + 4),
            if (end > start + 4) sourceBytes.sublist(start + 4, end),
          ]);
        },
      );

      await source.prefetch();
      expect(source.bufferedBytes, 16);
      final int callsBeforeSeek = networkRanges.length;
      final List<int> seekBytes = await source
          .read(8, 12)
          .expand((chunk) => chunk)
          .toList();
      expect(seekBytes, <int>[8, 9, 10, 11]);
      expect(networkRanges.length, callsBeforeSeek);

      source.dispose();
      expect(source.bufferedBytes, 0);
    });

    test(
      'falls through to ranged network reads beyond the RAM frontier',
      () async {
        final List<(int, int)> requested = <(int, int)>[];
        final ProgressiveRamAudioSource source = ProgressiveRamAudioSource(
          contentLength: 100,
          maxBytes: 12,
          byteStreamFactory: (int start, int end) {
            requested.add((start, end));
            return Stream<List<int>>.value(
              List<int>.filled(end - start, start),
            );
          },
        );
        final List<int> bytes = await source
            .read(40, 44)
            .expand((chunk) => chunk)
            .toList();
        expect(bytes, <int>[40, 40, 40, 40]);
        expect(requested, <(int, int)>[(40, 44)]);
        source.dispose();
      },
    );

    test(
      'upcoming RAM prefix expands into the bounded active-track cache',
      () async {
        final List<(int, int)> requested = <(int, int)>[];
        final ProgressiveRamAudioSource source = ProgressiveRamAudioSource(
          contentLength: 4096,
          maxBytes: 512,
          byteStreamFactory: (int start, int end) {
            requested.add((start, end));
            return Stream<List<int>>.value(
              List<int>.generate(end - start, (i) => i % 255),
            );
          },
        );
        await source.prefetch();
        source.expandActiveBuffer(2048);
        await Future<void>.delayed(Duration.zero);
        expect(source.bufferedBytes, 2048);
        expect(requested, <(int, int)>[(0, 512), (512, 2048)]);
        source.dispose();
        expect(source.bufferedBytes, 0);
      },
    );

    test('dispose cancels the active background HTTP byte stream', () async {
      bool cancelled = false;
      final StreamController<List<int>> network = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final ProgressiveRamAudioSource source = ProgressiveRamAudioSource(
        byteStreamFactory: (_, _) => network.stream,
      );
      final Future<void> warmup = source.prefetch();
      await Future<void>.delayed(Duration.zero);
      source.dispose();
      await warmup;
      expect(cancelled, isTrue);
      await network.close();
    });
  });

  test(
    'large JSON, LRC, and timed-caption payloads parse off the UI isolate',
    () async {
      final String jsonPayload = jsonEncode(<String, Object?>{
        'rows': List<String>.generate(5000, (int i) => 'record-$i'),
      });
      final Object? decoded = await decodeJsonPayload(jsonPayload);
      expect((decoded! as Map<String, dynamic>)['rows'], hasLength(5000));

      final String lrc = List<String>.generate(
        1200,
        (int i) =>
            '[00:${(i % 60).toString().padLeft(2, '0')}.00] ${'lyric ' * 8}$i',
      ).join('\n');
      final List<SyncedLyricLine> lrcLines =
          await LrclibLyricsService.parseLrcContentOffThread(lrc);
      expect(lrcLines, hasLength(1200));

      final String captionPayload = jsonEncode(<String, Object?>{
        'events': List<Map<String, Object?>>.generate(
          1200,
          (int i) => <String, Object?>{
            'tStartMs': i * 1000,
            'segs': <Map<String, String>>[
              <String, String>{'utf8': '${'caption ' * 8}$i'},
            ],
          },
        ),
      });
      final List<SyncedLyricLine> captionLines =
          await LrclibLyricsService.parseYouTubeTimedTextJson3OffThread(
            captionPayload,
          );
      expect(captionLines, hasLength(1200));
    },
  );

  group('Flute visual themes', () {
    test(
      'provides all four distinct curated canvases and legacy AMOLED keys',
      () {
        expect(
          AuroraTheme.themeFor(ThemeSurfaceMode.midnightLiquid)
              .scaffoldBackgroundColor,
          AuroraColors.studioCanvas,
        );
        expect(
          AuroraTheme.themeFor(ThemeSurfaceMode.amoledNoir)
              .scaffoldBackgroundColor,
          AuroraColors.pitchBlack,
        );
        expect(
          AuroraTheme.themeFor(ThemeSurfaceMode.warmVinyl)
              .scaffoldBackgroundColor,
          AuroraColors.warmCanvas,
        );
        expect(
          AuroraTheme.themeFor(ThemeSurfaceMode.studioSlate)
              .scaffoldBackgroundColor,
          AuroraColors.slateCanvas,
        );
        final ThemeData warm = AuroraTheme.themeFor(ThemeSurfaceMode.warmVinyl);
        final ThemeData slate = AuroraTheme.themeFor(
          ThemeSurfaceMode.studioSlate,
        );
        expect(warm.colorScheme.primary, AuroraColors.warmAccent);
        expect(warm.colorScheme.onSurface, AuroraColors.warmText);
        expect(
          warm.bottomSheetTheme.modalBackgroundColor,
          AuroraColors.warmSurface,
        );
        expect(slate.colorScheme.primary, AuroraColors.slateAccent);
        expect(slate.colorScheme.onSurface, AuroraColors.slateText);
        expect(
          slate.bottomSheetTheme.modalBackgroundColor,
          AuroraColors.slateSurface,
        );
        expect(
          ThemeSurfaceMode.fromStorageKey('true_black'),
          ThemeSurfaceMode.amoledNoir,
        );
        expect(
          ThemeSurfaceMode.fromStorageKey('matte_oled'),
          ThemeSurfaceMode.midnightLiquid,
        );
      },
    );
  });

  testWidgets(
    'morph control, directional shimmer, and inner artwork rim render',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                MorphingPlayPauseIcon(isPlaying: false),
                ShimmerBox(width: 120, height: 18),
                OnlineTrackArtwork(artworkUrl: null, size: 64),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(AnimatedIcon), findsOneWidget);
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(find.byType(ClipRRect), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MorphingPlayPauseIcon(isPlaying: true)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.byType(AnimatedIcon), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('SaveBurstRing animates on an optimistic save transition', (
    WidgetTester tester,
  ) async {
    bool saved = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) => Center(
              child: TextButton(
                onPressed: () => setState(() => saved = !saved),
                child: SaveBurstRing(
                  active: saved,
                  child: const SizedBox(width: 42, height: 42),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CustomPaint), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 200));
  });
}
