import 'dart:async';

import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/floating_island_bridge.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/database/recent_search_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/core/widgets/top_floating_pill.dart';
import 'package:flute/features/home/presentation/home_screen.dart';
import 'package:flute/features/onboarding/presentation/auth_session_provider.dart';
import 'package:flute/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:flute/features/search/presentation/search_screen.dart';
import 'package:flute/features/settings/presentation/settings_screen.dart';
import 'package:flute/main.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _MemStorage implements SecureStorageService {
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

class _AlwaysOnline implements ConnectivityService {
  final StreamController<bool> _ctrl = StreamController<bool>.broadcast();

  @override
  Stream<bool> get onStatusChanged => _ctrl.stream;

  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() => _ctrl.close();
}

class _CountingCloudProvider implements CloudStorageProvider {
  int signInCalls = 0;
  int getCurrentAccountCalls = 0;
  int listFilesCalls = 0;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<CloudAccountProfile> signIn() async {
    signInCalls += 1;
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-session',
      email: 'listener@flute.test',
      displayName: 'Session Listener',
      rootFolderId: 'root-session',
    );
  }

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async {
    getCurrentAccountCalls += 1;
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-session',
      email: 'listener@flute.test',
      displayName: 'Session Listener',
      rootFolderId: 'root-session',
    );
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<String> ensureRootFolder() async => 'root-session';

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async {
    listFilesCalls += 1;
    return <CloudAudioFile>[
      const CloudAudioFile(
        remoteFileId: 'drive-1',
        cloudType: CloudProviderType.googleDrive,
        fileName: 'Vault Horizon.mp3',
        title: 'Vault Horizon',
        durationMs: 185000,
      ),
    ];
  }

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest r, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => CloudAudioFile(
    remoteFileId: remoteFileId,
    cloudType: CloudProviderType.googleDrive,
    fileName: '$newTitle.mp3',
    title: newTitle,
  );

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<Uint8List> fetchHeaderBytes(String r, {int maxBytes = 65536}) async =>
      Uint8List(0);

  @override
  Future<CloudStorageQuota> getStorageQuota() async => const CloudStorageQuota(
    usedBytes: 512 * 1024 * 1024,
    limitBytes: 15000000000,
  );

  @override
  Future<String?> loadMetadataFile({required String fileName}) async => null;

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {}
}

class _LiveSearchOnlineMusic implements OnlineMusicProvider {
  final List<String> queriedTerms = <String>[];
  final List<String> resolvedUrls = <String>[];

  static final List<OnlineTrackResult> _catalog = <OnlineTrackResult>[
    const OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'moon-1',
      title: 'Moonlight Echo',
      artist: 'Aurora Band',
      album: 'Lunar Skies',
      encryptedMediaUrl: 'enc-moon-1',
      durationMs: 205000,
    ),
    const OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'moon-2',
      title: 'Talking to the Moon',
      artist: 'Bruno Mars',
      album: 'Doo-Wops',
      encryptedMediaUrl: 'enc-moon-2',
      durationMs: 218000,
    ),
    const OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'moon-3',
      title: 'Moonshadow',
      artist: 'Cat Stevens',
      album: 'Teaser',
      encryptedMediaUrl: 'enc-moon-3',
      durationMs: 170000,
    ),
  ];

  @override
  String get providerId => 'aggregated';

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    queriedTerms.add(query);
    final List<OnlineTrackResult> filtered =
        StrictQueryRelevanceFilter.filterMergeAndRank(query, _catalog);
    return OnlineSearchPage(
      items: filtered,
      page: page,
      hasMore: false,
      total: filtered.length,
    );
  }

  @override
  Future<Uri> resolveAudioStream(
    String sourcePayload,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    resolvedUrls.add(sourcePayload);
    return Uri.parse('https://stream.example.com/$sourcePayload.mp4');
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String sourcePayload,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    resolvedUrls.add(sourcePayload);
    return ResolvedAudioStream(
      streamUri: Uri.parse('https://stream.example.com/$sourcePayload.mp4'),
    );
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String sourcePayload,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://stream.example.com/$sourcePayload.mp4')];

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  void clearCache() {}
}

class _StubPlayerAdapter implements AudioPlayerAdapter {
  final StreamController<FluteProcessingState> _proc =
      StreamController<FluteProcessingState>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _buf =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _dur =
      StreamController<Duration?>.broadcast();
  final StreamController<AudioPlayerError> _err =
      StreamController<AudioPlayerError>.broadcast();

  bool isPlayingNow = false;
  final List<String> playedUris = <String>[];

  @override
  Stream<FluteProcessingState> get processingStateStream => _proc.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get bufferedPositionStream => _buf.stream;
  @override
  Stream<Duration?> get durationStream => _dur.stream;
  @override
  Stream<AudioPlayerError> get errorStream => _err.stream;

  @override
  FluteProcessingState get processingState => FluteProcessingState.ready;
  @override
  bool get playing => isPlayingNow;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(seconds: 185);
  @override
  double get speed => 1.0;

  @override
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  }) async {
    playedUris.add(uri.toString());
    _proc.add(FluteProcessingState.ready);
    _dur.add(const Duration(seconds: 185));
    return const Duration(seconds: 185);
  }

  @override
  Future<void> play() async {
    isPlayingNow = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    isPlayingNow = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    isPlayingNow = false;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async => _pos.add(position);

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {
    await _proc.close();
    await _playing.close();
    await _pos.close();
    await _buf.close();
    await _dur.close();
    await _err.close();
  }
}

void main() {
  test('Single-login cold boot restores cached Drift session immediately without interactive signIn()', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final _CountingCloudProvider cloud = _CountingCloudProvider();
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[cloud],
    );
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: registry,
    );

    // Seed active session from a previous login
    await libRepo.upsertAccountProfile(
      const CloudAccountProfile(
        providerType: CloudProviderType.googleDrive,
        accountId: 'acc-session',
        email: 'listener@flute.test',
        displayName: 'Session Listener',
        rootFolderId: 'root-session',
      ),
    );

    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        cloudProviderRegistryProvider.overrideWithValue(registry),
      ],
    );
    addTearDown(container.dispose);

    // Wait for AuthSessionController.build()
    CloudAccount? session;
    for (int i = 0; i < 10; i++) {
      session = await container.read(authSessionProvider.future);
      if (session != null) {
        break;
      }
    }

    expect(session, isNotNull);
    expect(session!.accountEmail, 'listener@flute.test');
    expect(cloud.signInCalls, 0);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(cloud.getCurrentAccountCalls, greaterThanOrEqualTo(1));
  });

  test('StrictQueryRelevanceFilter supports >=2 char word prefix matching and RecentSearchRepository excludes raw typed queries', () async {
    final List<OnlineTrackResult> hits =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'mo',
          _LiveSearchOnlineMusic._catalog,
        );
    expect(hits.map((t) => t.title), contains('Moonlight Echo'));
    expect(hits.map((t) => t.title), contains('Moonshadow'));

    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final RecentSearchRepository recentRepo = RecentSearchRepository(db);

    // Even if legacy query rows exist in SQLite, watch/getRecentEntries return played songs/entities only.
    await db
        .into(db.recentSearches)
        .insert(
          RecentSearchesCompanion.insert(
            entryKey: 'q:typo_moooon',
            entryType: const Value<String>('query'),
            title: 'moooon',
            updatedAt: Value<DateTime>(DateTime.now()),
          ),
        );
    await recentRepo.recordTrack(_LiveSearchOnlineMusic._catalog.first);

    final List<RecentSearchItem> recents = await recentRepo.getRecentEntries();
    expect(recents.length, 1);
    expect(recents.first.title, 'Moonlight Echo');
  });

  test('FloatingIslandController syncs toggle, permission, foreground auto-hide, and native transport callbacks safely', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const MethodChannel testChannel = MethodChannel(
      'com.flute.app/floating_island_test',
    );
    final List<MethodCall> calls = <MethodCall>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(testChannel, (MethodCall call) async {
          calls.add(call);
          switch (call.method) {
            case 'isSupported':
              return true;
            case 'hasOverlayPermission':
              return false;
            case 'requestOverlayPermission':
              return true;
            default:
              return null;
          }
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(testChannel, null);
    });

    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final _CountingCloudProvider cloud = _CountingCloudProvider();
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[cloud],
    );
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: registry,
    );
    final _StubPlayerAdapter player = _StubPlayerAdapter();
    final FluteAudioHandler handler = FluteAudioHandler(
      streamResolver: LibraryStreamSourceResolver(libRepo),
      playerAdapter: player,
      queueManager: QueueManager(),
    );
    addTearDown(handler.dispose);

    final _MemStorage storage = _MemStorage();
    final FloatingIslandChannelClient client = FloatingIslandChannelClient(
      channel: testChannel,
    );

    final ProviderContainer container = ProviderContainer(
      overrides: [
        secureStorageServiceProvider.overrideWithValue(storage),
        floatingIslandClientProvider.overrideWithValue(client),
        audioHandlerProvider.overrideWithValue(handler),
      ],
    );
    addTearDown(container.dispose);

    final FloatingIslandController controller = container.read(
      floatingIslandControllerProvider.notifier,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final bool granted = await controller.setEnabled(true);
    expect(granted, isTrue);
    expect(storage.values['flute_floating_island_enabled'], 'true');
    expect(calls.any((c) => c.method == 'requestOverlayPermission'), isTrue);
    expect(
      calls.any(
        (c) => c.method == 'setEnabled' && c.arguments['enabled'] == true,
      ),
      isTrue,
    );

    controller.setAppForeground(false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(
      calls.any(
        (c) =>
            c.method == 'setAppForegroundState' &&
            c.arguments['foreground'] == false,
      ),
      isTrue,
    );

    // Simulate native capsule Next button tap -> invokes handler.skipToNext cleanly
    await handler.playTracks(<PlayableTrack>[
      const PlayableTrack(
        trackId: 1,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-1',
        title: 'Song A',
      ),
      const PlayableTrack(
        trackId: 2,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-2',
        title: 'Song B',
      ),
    ]);
    expect(handler.currentSnapshot.currentTrack?.title, 'Song A');

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          testChannel.name,
          testChannel.codec.encodeMethodCall(
            const MethodCall('onTransportAction', 'next'),
          ),
          (_) {},
        );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(handler.currentSnapshot.currentTrack?.title, 'Song B');
  });

  testWidgets(
    'End-to-End UI on 360x640: Live Search at 2 chars + Prewarm + Saved Green Tick + Played-Only Recent + Quick Picks Playlist Tap Never Interrupts Playback + Redesigned Pages',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        hideTopFloatingPill();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await db.close();
      });

      final _MemStorage storage = _MemStorage();
      final _CountingCloudProvider cloud = _CountingCloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _LiveSearchOnlineMusic onlineMusic = _LiveSearchOnlineMusic();
      final StreamLinkResolverRegistry linkReg = StreamLinkResolverRegistry(
        const <StreamLinkResolver>[],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
        streamLinks: linkReg,
        onlineMusic: onlineMusic,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: registry,
      );

      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        autoRestorePlaylists: false,
      );

      // Save "Moonlight Echo" inside a playlist -> should show green ✓ tick in Search!
      final Playlist mixPlaylist = await playlistRepo.createPlaylist(
        name: 'Night Vibes',
      );
      final Track savedMoon = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: _LiveSearchOnlineMusic._catalog.first,
        inLibrary: false,
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: mixPlaylist.id,
        trackId: savedMoon.id,
      );
      final Track playlistOnlySong = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: _LiveSearchOnlineMusic._catalog[1],
        inLibrary: false,
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: mixPlaylist.id,
        trackId: playlistOnlySong.id,
      );

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureStorageServiceProvider.overrideWithValue(storage),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkReg),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(_AlwaysOnline()),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify Quick Picks smart tap behavior on Home:
      // Start playing "Vault Horizon" first
      expect(find.byType(HomeScreen), findsOneWidget);
      await tester.tap(find.text('Vault Horizon').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(handler.currentSnapshot.currentTrack?.title, 'Vault Horizon');

      // Tap Quick Pick PLAYLIST tile "Night Vibes" -> opens PlaylistDetailScreen WITHOUT interrupting "Vault Horizon"!
      await tester.tap(find.text('Night Vibes').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byType(PlaylistDetailScreen), findsOneWidget);
      expect(handler.currentSnapshot.currentTrack?.title, 'Vault Horizon');

      // Pop back to Home
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // 2. Switch to Search tab & test 2-char Live Typing without pressing Enter
      onlineMusic.queriedTerms.clear();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Search'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SearchScreen), findsOneWidget);

      // 1 char ('m') does NOT fire remote search
      await tester.enterText(find.byType(TextField).last, 'm');
      await tester.pump(const Duration(milliseconds: 160));
      expect(onlineMusic.queriedTerms, isEmpty);

      // 2 chars ('mo') fires search immediately after 120ms debounce + prewarms streams!
      await tester.enterText(find.byType(TextField).last, 'mo');
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 50));

      expect(onlineMusic.queriedTerms, <String>['mo']);
      expect(find.text('Moonlight Echo'), findsOneWidget);
      expect(find.text('Moonshadow'), findsOneWidget);
      // Pre-warm resolved stream payloads in RAM automatically!
      expect(onlineMusic.resolvedUrls, contains('enc-moon-1'));
      expect(onlineMusic.resolvedUrls, contains('enc-moon-3'));

      // "Moonlight Echo" is saved in a playlist -> green ✓ badge appears in Search!
      expect(find.byTooltip('Saved in collection'), findsWidgets);

      // Tap "Moonshadow" to play -> logs into Recent Played (while raw query 'mo' is NEVER logged)
      await tester.tap(find.text('Moonshadow'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(handler.currentSnapshot.currentTrack?.title, 'Moonshadow');

      // Clear search -> Recent Played displays ONLY played song "Moonshadow", NEVER "mo"
      await tester.tap(find.byTooltip('Clear online search'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Recent played'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.text('Moonshadow'),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('Remove recent search'), findsOneWidget);
      expect(find.text('mo'), findsNothing);

      // 3. Verify 3-tab dock omits Library tab while Drift keeps inLibrary==true separation
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Library'),
        ),
        findsNothing,
      );
      final List<Track> libraryOnly =
          (await tester.runAsync(
            () => libRepo.getTracksForAccount(account.id),
          )) ??
          const <Track>[];
      expect(libraryOnly.map((Track t) => t.title), <String>['Vault Horizon']);

      // 4. Open Settings from Home/Playlists -> verify grouped Floating Island Capsule section
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Home'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byTooltip('Account & Settings').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Floating Island Capsule'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
