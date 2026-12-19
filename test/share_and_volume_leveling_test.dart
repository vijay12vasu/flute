import 'dart:io';

import 'package:flute/audio/floating_island_bridge.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/providers/playback_preferences_provider.dart';
import 'package:flute/features/library/presentation/library_providers.dart';
import 'package:flute/features/settings/presentation/settings_screen.dart';
import 'package:flute/core/services/share_intent_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _TestFloatingIslandController extends FloatingIslandController {
  @override
  FloatingIslandState build() => const FloatingIslandState();
}

void main() {
  group('ShareIntentParser', () {
    test('extracts YouTube video URLs from title-prefixed shares', () {
      final SharedContent? parsed = ShareIntentParser.parse(
        'Check out Pasoori https://youtu.be/abc123?t=22.',
      );
      expect(parsed?.kind, SharedContentKind.trackUrl);
      expect(parsed?.value, 'https://youtu.be/abc123?t=22');
    });

    test('classifies Spotify track and playlist URLs', () {
      final SharedContent? track = ShareIntentParser.parse(
        'https://open.spotify.com/track/abc123?si=share',
      );
      final SharedContent? playlist = ShareIntentParser.parse(
        'Listen https://open.spotify.com/playlist/xyz456.',
      );
      expect(track?.kind, SharedContentKind.trackUrl);
      expect(track?.value, 'https://open.spotify.com/track/abc123?si=share');
      expect(playlist?.kind, SharedContentKind.playlistUrl);
      expect(playlist?.value, 'https://open.spotify.com/playlist/xyz456');
    });

    test('keeps plain text shares as search text', () {
      final SharedContent? parsed = ShareIntentParser.parse(
        'Pasoori by Shae Gill',
      );
      expect(parsed?.kind, SharedContentKind.searchText);
      expect(parsed?.value, 'Pasoori by Shae Gill');
    });
  });

  test('Android manifest accepts text/plain ACTION_SEND', () {
    final String manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains('android.intent.action.SEND'));
    expect(manifest, contains('android:mimeType="text/plain"'));
  });

  testWidgets('Smart Volume Leveling toggles without overflow at 360x640', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final CloudAccount account = CloudAccount(
      id: 1,
      cloudType: CloudProviderType.localDevice,
      accountEmail: 'guest@flute.local',
      isActive: true,
      createdAt: DateTime.utc(2026, 1, 1),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        allAccountTracksProvider(
          account.id,
        ).overrideWith((Ref ref) => Stream<List<Track>>.value(const <Track>[])),
        floatingIslandControllerProvider.overrideWith(
          _TestFloatingIslandController.new,
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: SettingsScreen(account: account)),
      ),
    );
    await tester.pumpAndSettle();

    final Finder title = find.text('Smart Volume Leveling');
    await tester.scrollUntilVisible(title, 260);
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(
      find.text(
        'Keep quiet YouTube, Drive, and studio tracks at one consistent volume',
      ),
      findsOneWidget,
    );
    expect(
      container.read(playbackPreferencesProvider).volumeLevelingEnabled,
      isFalse,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('smart_volume_leveling_switch')),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(playbackPreferencesProvider).volumeLevelingEnabled,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
