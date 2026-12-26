import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/recent_search_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/theme/aurora_theme.dart';
import 'package:flute/core/widgets/online_track_artwork.dart';
import 'package:flute/features/onboarding/presentation/connected_main_shell.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/features/search/presentation/artist_album_screen.dart';
import 'package:flute/features/search/presentation/search_providers.dart';
import 'package:flute/features/search/presentation/search_screen.dart';
import 'package:flute/main.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';

class _OnlineConnectivity implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

class _SearchTestCloudProvider implements CloudStorageProvider {
  final Map<String, String> metadataFiles = <String, String>{};
  final List<String> deletedIds = <String>[];
  final List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'drive-track-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'drive_song.mp3',
      title: 'Drive Song',
      durationMs: 180000,
    ),
  ];

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {
    deletedIds.add(remoteFileId);
  }

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async {
    return CloudAudioFile(
      remoteFileId: remoteFileId,
      cloudType: CloudProviderType.googleDrive,
      fileName: '$remoteFileId.mp3',
      title: newTitle,
    );
  }

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 500, limitBytes: 2000);

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<String> ensureRootFolder() async => 'locked-folder';

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async =>
      const CloudAccountProfile(
        providerType: CloudProviderType.googleDrive,
        accountId: 'acc-1',
        email: 'user@flute.test',
        displayName: 'Flute Listener',
        rootFolderId: 'locked-folder',
      );

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async => remoteFiles;

  @override
  Future<String?> loadMetadataFile({required String fileName}) async =>
      metadataFiles[fileName];

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {
    metadataFiles[fileName] = jsonContent;
  }

  @override
  Future<CloudAccountProfile> signIn() async => (await getCurrentAccount())!;

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
}

class _FakeOnlineMusicProvider implements OnlineMusicProvider {
  bool throwNetworkError = false;
  List<OnlineTrackResult>? customPage1Items;
  final List<(String, int)> searchedPages = <(String, int)>[];
  final List<(String, AudioQualityMode)> resolvedCalls =
      <(String, AudioQualityMode)>[];

  @override
  String get providerId => 'jiosaavn';

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    searchedPages.add((query, page));
    if (throwNetworkError) {
      throw const OnlineMusicException(
        'No internet connection — Online Search requires network access.',
        code: 'jiosaavn_offline',
        isNetworkError: true,
      );
    }
    if (page == 1 && customPage1Items != null) {
      return OnlineSearchPage(
        items: customPage1Items!,
        page: 1,
        hasMore: false,
        total: customPage1Items!.length,
      );
    }
    if (page == 1) {
      return const OnlineSearchPage(
        items: <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: 'jiosaavn',
            remoteId: 's-101',
            title: 'Midnight Horizon',
            encryptedMediaUrl: 'enc-token-101',
            durationMs: 215000,
            supports320kbps: true,
            artist: 'Aria Vox',
            album: 'Neon OST',
            artworkUrl: 'https://c.saavncdn.com/101/midnight-500x500.jpg',
          ),
          OnlineTrackResult(
            providerId: 'jiosaavn',
            remoteId: 's-102',
            title: 'Starlight Pulse',
            encryptedMediaUrl: 'enc-token-102',
            durationMs: 185000,
            artist: 'Synth Wave',
            album: 'Night Drive',
            artworkUrl: 'https://c.saavncdn.com/102/starlight-500x500.jpg',
          ),
        ],
        page: 1,
        hasMore: true,
        total: 3,
      );
    }
    return const OnlineSearchPage(
      items: <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: 'jiosaavn',
          remoteId: 's-103',
          title: 'Dawn Echoes',
          encryptedMediaUrl: 'enc-token-103',
          durationMs: 205000,
          artist: 'Solaris',
          album: 'First Light',
          artworkUrl: 'https://c.saavncdn.com/103/dawn-500x500.jpg',
        ),
      ],
      page: 2,
      hasMore: false,
      total: 3,
    );
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[await resolveAudioStream(encryptedMediaUrl, quality)];

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: await resolveAudioStream(streamToken, quality),
    contentType: 'audio/mp4',
  );

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    return <String>['$trimmed Horizon', '$trimmed Mix'];
  }

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

  @override
  void clearCache() {}

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    resolvedCalls.add((encryptedMediaUrl, quality));
    final String suffix = switch (quality) {
      AudioQualityMode.lowData => '48',
      AudioQualityMode.balanced => '96',
      AudioQualityMode.high => '320',
    };
    return Uri.parse(
      'https://aac.saavncdn.com/${encryptedMediaUrl}_$suffix.mp4',
    );
  }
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

  bool _isPlaying = false;
  FluteProcessingState _state = FluteProcessingState.idle;
  Uri? lastLoadedUri;

  @override
  bool get playing => _isPlaying;

  @override
  FluteProcessingState get processingState => _state;

  @override
  Duration get position => Duration.zero;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  double get speed => 1.0;

  @override
  Duration? get duration => const Duration(minutes: 3, seconds: 35);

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
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  }) async {
    lastLoadedUri = uri;
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _dur.add(const Duration(minutes: 3, seconds: 35));
    return const Duration(minutes: 3, seconds: 35);
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _state = FluteProcessingState.idle;
    _playing.add(false);
    _proc.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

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
  testWidgets(
    'Online Search tab searches with debounce, streams immediately on tap, saves to Library without Drive APIs, and handles offline retry on 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final _SearchTestCloudProvider cloud = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _FakeOnlineMusicProvider onlineMusic = _FakeOnlineMusicProvider();
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final _StubPlayerAdapter player = _StubPlayerAdapter();

      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
        onTrackStarted: (track) => libRepo.recordTrackPlayed(track.trackId),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Verify 3 bottom tabs exist (Settings moved to top-right avatar) & Library removed
      final Finder dock = find.byKey(
        const ValueKey<String>('flute_navigation_dock'),
      );
      expect(
        find.descendant(of: dock, matching: find.text('Home')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Library')),
        findsNothing,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Search')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Playlists')),
        findsOneWidget,
      );
      expect(find.text('Settings'), findsNothing);
      expect(find.byTooltip('Account & Settings'), findsWidgets);

      // Switch to Search tab
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Search'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Browse moods & languages'), findsOneWidget);

      // Enter query -> waits 120ms for instant live-typing playable results
      await tester.enterText(find.byType(TextField).last, 'midnight');
      await tester.pump(const Duration(milliseconds: 140));
      await tester.pump(const Duration(milliseconds: 80));

      expect(onlineMusic.searchedPages, <(String, int)>[('midnight', 1)]);
      expect(find.text('Top result'), findsOneWidget);
      expect(find.text('Midnight Horizon'), findsOneWidget);
      expect(find.textContaining('Aria Vox'), findsWidgets);
      expect(find.text('Starlight Pulse'), findsOneWidget);
      expect(find.byType(OnlineTrackArtwork), findsWidgets);

      final Finder searchVerticalScrollable = find
          .descendant(
            of: find.descendant(
              of: find.byType(SearchScreen),
              matching: find.byType(CustomScrollView),
            ),
            matching: find.byType(Scrollable),
          )
          .first;

      // Scroll down to pagination footer (auto-triggers loadMore or shows Load More Songs button)
      await tester.scrollUntilVisible(
        find.byWidgetPredicate(
          (Widget w) =>
              w is Text &&
              (w.data == 'Load More Songs' || w.data == 'Dawn Echoes'),
        ),
        140,
        scrollable: searchVerticalScrollable,
      );
      await tester.pump();
      if (find.text('Load More Songs').evaluate().isNotEmpty) {
        await tester.tap(find.text('Load More Songs'));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 150));
      expect(onlineMusic.searchedPages, <(String, int)>[
        ('midnight', 1),
        ('midnight', 2),
      ]);
      expect(find.text('Dawn Echoes'), findsOneWidget);
      expect(find.text('Load More Songs'), findsNothing);

      // Scroll back up cleanly and tap Top Result to stream immediately
      await tester.scrollUntilVisible(
        find.text('Midnight Horizon'),
        -180,
        scrollable: searchVerticalScrollable,
      );
      await tester.pump();
      await tester.tap(find.text('Midnight Horizon'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        player.lastLoadedUri.toString(),
        'https://aac.saavncdn.com/enc-token-101_96.mp4',
      );
      expect(
        onlineMusic.resolvedCalls,
        containsAllInOrder(<(String, AudioQualityMode)>[
          ('enc-token-101', AudioQualityMode.balanced),
          ('enc-token-102', AudioQualityMode.balanced),
        ]),
      );

      // Mini-Player shows track + artwork + artist; Now Playing hides source labels
      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.text('JioSaavn • Audio Stream'), findsNothing);
      expect(find.text('Aria Vox'), findsWidgets);
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // Add to a playlist directly from Search -> strictly stays OUT of Library Vault
      await tester.tap(find.byTooltip('Add to Playlist').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('New'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField).last, 'Search Mix');
      await tester.tap(find.text('Create'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Verify Midnight Horizon does NOT pollute account tracks with inLibrary == true
      final List<Track> libraryOnly =
          await tester.runAsync(
            () => libRepo.getTracksForAccount(account.id),
          ) ??
          const <Track>[];
      expect(
        libraryOnly.where((Track t) => t.title == 'Midnight Horizon'),
        isEmpty,
      );

      // Verify Midnight Horizon IS inside Search Mix playlist
      await tester.tap(find.text('Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.drag(find.text('Favorites'), const Offset(0, -340));
      await tester.pump();
      await tester.tap(find.text('Search Mix'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.text('Midnight Horizon'),
        ),
        findsOneWidget,
      );
      expect(cloud.deletedIds, isEmpty);

      // Pop back to shell and test offline search recovery
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      // Offline search error renders Retry card cleanly and recovers on retry
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Search'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      onlineMusic.throwNetworkError = true;
      await tester.enterText(find.byType(TextField).last, 'offline test');
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text("Couldn't reach music servers — Retry"), findsOneWidget);

      onlineMusic.throwNetworkError = false;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        find.descendant(
          of: find.byType(SearchScreen),
          matching: find.text('Midnight Horizon'),
        ),
        findsOneWidget,
      );

      await tester.pump(const Duration(milliseconds: 1900));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SearchScreen locks Top result to Tier 1 studio original and puts Tier 3 variants under Remixes & other versions at bottom on 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final _SearchTestCloudProvider cloud = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final _FakeOnlineMusicProvider onlineMusic = _FakeOnlineMusicProvider()
        ..customPage1Items = const <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: OnlineSourceProviders.youtube,
            remoteId: 'slowed-kesariya',
            title: 'Kesariya (Slowed + Reverb)',
            artist: 'Slowed Vibes',
            durationMs: 280000,
            encryptedMediaUrl: 'https://youtube.com/watch?v=kesariya-slow',
          ),
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'studio-kesariya',
            title: 'Kesariya',
            artist: 'Arijit Singh',
            album: 'Brahmastra',
            durationMs: 268000,
            encryptedMediaUrl: 'enc-kesariya',
          ),
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'acoustic-kesariya',
            title: 'Kesariya (Unplugged)',
            artist: 'Arijit Singh',
            album: 'Brahmastra',
            durationMs: 215000,
            encryptedMediaUrl: 'enc-kesariya-unplugged',
          ),
        ];

      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: _StubPlayerAdapter(),
        queueManager: QueueManager(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, 'kesariya');
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();

      expect(find.text('Top result'), findsOneWidget);
      expect(find.text('Kesariya'), findsWidgets);
      expect(find.text('Songs'), findsNWidgets(2));

      final Finder scroll = find
          .descendant(
            of: find.byType(CustomScrollView).last,
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Remixes & other versions'),
        120,
        scrollable: scroll,
      );
      expect(find.text('Remixes & other versions'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Kesariya (Slowed + Reverb)'),
        120,
        scrollable: scroll,
      );
      expect(find.text('Kesariya (Slowed + Reverb)'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ConnectedMainShell uses a compact dock that collapses under the mini-player at 412x915 and 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final _SearchTestCloudProvider cloudProvider = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloudProvider],
      );
      final _FakeOnlineMusicProvider onlineMusic = _FakeOnlineMusicProvider()
        ..customPage1Items = const <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'geometry-kesariya',
            title: 'Kesariya',
            artist: 'Arijit Singh',
            album: 'Brahmastra',
            durationMs: 268000,
            encryptedMediaUrl: 'enc-geometry-kesariya',
          ),
        ];
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final ValueNotifier<ThemeSurfaceMode> themeMode =
          ValueNotifier<ThemeSurfaceMode>(ThemeSurfaceMode.midnightLiquid);
      addTearDown(themeMode.dispose);
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: _StubPlayerAdapter(),
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: ValueListenableBuilder<ThemeSurfaceMode>(
            valueListenable: themeMode,
            builder: (BuildContext context, ThemeSurfaceMode mode, _) =>
                MaterialApp(
                  theme: AuroraTheme.themeFor(mode),
                  home: ConnectedMainShell(account: account),
                ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'kesariya');
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kesariya').first);
      await tester.pump(const Duration(milliseconds: 200));

      final Finder dock = find.byKey(
        const ValueKey<String>('flute_navigation_dock'),
      );
      expect(dock, findsOneWidget);
      final Finder searchScrollable = find.byType(Scrollable).first;
      await tester.drag(searchScrollable, const Offset(0, 420));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: dock, matching: find.text('Home')));
      await tester.pumpAndSettle();
      final Finder homeScrollable = find.byType(Scrollable).first;
      for (final Size size in <Size>[
        const Size(412, 915),
        const Size(360, 640),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final Rect miniRect = tester.getRect(find.byType(MiniPlayerBar));
        final Rect dockRect = tester.getRect(dock);
        expect(dockRect.height, 60);
        expect(miniRect.bottom, lessThanOrEqualTo(dockRect.top));
        expect(
          find.descendant(
            of: find.byType(MiniPlayerBar),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: dock, matching: find.byType(BackdropFilter)),
          findsNothing,
        );

        await tester.drag(homeScrollable, const Offset(0, -420));
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(homeScrollable).position.pixels,
          greaterThan(24),
        );
        final Rect hiddenMiniRect = tester.getRect(find.byType(MiniPlayerBar));
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey<String>('flute_navigation_collapse')),
              )
              .height,
          0,
        );
        final double safeAreaBottom = size.height - tester.view.padding.bottom;
        expect(hiddenMiniRect.bottom, greaterThan(miniRect.bottom));
        expect(
          safeAreaBottom - hiddenMiniRect.bottom,
          inInclusiveRange(0.0, 16.0),
        );
        await tester.drag(homeScrollable, const Offset(0, 480));
        await tester.pumpAndSettle();
        expect(tester.getRect(dock).height, 60);
      }
      for (final ThemeSurfaceMode mode in <ThemeSurfaceMode>[
        ThemeSurfaceMode.warmVinyl,
        ThemeSurfaceMode.studioSlate,
        ThemeSurfaceMode.amoledNoir,
      ]) {
        themeMode.value = mode;
        await tester.pumpAndSettle();
        final Color baseSurface = AuroraTheme.themeFor(mode)
            .colorScheme
            .surface;
        bool hasSurfaceColor(Finder owner, double alpha) {
          final Color expected = baseSurface.withValues(alpha: alpha);
          return tester
              .widgetList<DecoratedBox>(
                find.descendant(of: owner, matching: find.byType(DecoratedBox)),
              )
              .any(
                (DecoratedBox box) =>
                    box.decoration is BoxDecoration &&
                    (box.decoration as BoxDecoration).color == expected,
              );
        }

        expect(hasSurfaceColor(dock, 0.96), isTrue);
        expect(hasSurfaceColor(find.byType(MiniPlayerBar), 0.95), isTrue);
      }

      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            theme: AuroraTheme.themeFor(ThemeSurfaceMode.studioSlate),
            home: ArtistAlbumScreen(
              account: account,
              title: 'Arijit Singh',
              isAlbum: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Top Tracks'), findsOneWidget);
      final Finder artistScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Albums / Releases'),
        100,
        scrollable: artistScroll,
      );
      expect(find.text('Albums / Releases'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ConnectedMainShell anchors MiniPlayerBar and nav dock behind simulated 300px keyboard on Search tab (360x640)',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final _SearchTestCloudProvider cloudProvider = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloudProvider],
      );
      final _FakeOnlineMusicProvider onlineMusic = _FakeOnlineMusicProvider()
        ..customPage1Items = const <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'studio-kesariya',
            title: 'Kesariya',
            artist: 'Arijit Singh',
            album: 'Brahmastra',
            durationMs: 268000,
            encryptedMediaUrl: 'enc-kesariya',
          ),
        ];
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(home: ConnectedMainShell(account: account)),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Search tab & start active song so MiniPlayerBar appears.
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'kesariya');
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kesariya').first);
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(MiniPlayerBar), findsOneWidget);
      final Finder dock = find.byKey(
        const ValueKey<String>('flute_navigation_dock'),
      );
      expect(dock, findsOneWidget);
      final Rect miniRect = tester.getRect(find.byType(MiniPlayerBar));
      final Rect navRect = tester.getRect(dock);
      expect(navRect.height, 60);
      expect(miniRect.bottom, lessThanOrEqualTo(navRect.top));

      // Simulate 300px Android soft keyboard opening on 640px height screen.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      final double miniTop = tester.getTopLeft(find.byType(MiniPlayerBar)).dy;
      final double navTop = tester.getTopLeft(dock).dy;
      // Both must remain pinned below y=450 (behind keyboard), NOT pushed above y=340.
      expect(miniTop, greaterThan(450.0));
      expect(navTop, greaterThan(530.0));
      expect(tester.takeException(), isNull);

      // The same bottom stack remains separated on a tall phone layout.
      tester.view.viewInsets = FakeViewPadding.zero;
      tester.view.physicalSize = const Size(412, 915);
      await tester.pumpAndSettle();
      final Rect tallMiniRect = tester.getRect(find.byType(MiniPlayerBar));
      final Rect tallNavRect = tester.getRect(dock);
      expect(tallMiniRect.bottom, lessThanOrEqualTo(tallNavRect.top));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Empty Search screen renders Recent played above Trending now on 360x640 and collapses cleanly when cleared',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final _SearchTestCloudProvider cloudProvider = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloudProvider],
      );
      final _FakeOnlineMusicProvider onlineMusic = _FakeOnlineMusicProvider();
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await RecentSearchRepository(db).recordTrack(
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'recent-kesariya',
          title: 'Kesariya',
          artist: 'Arijit Singh',
          durationMs: 268000,
          encryptedMediaUrl: 'enc-kesariya',
        ),
      );

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
            trendingTracksProvider.overrideWith(
              () => TrendingTracksController(
                seedTracks: const <OnlineTrackResult>[
                  OnlineTrackResult(
                    providerId: OnlineSourceProviders.jiosaavn,
                    remoteId: 'trend-1',
                    title: 'Starboy',
                    artist: 'The Weeknd',
                    durationMs: 230000,
                    encryptedMediaUrl: 'enc-starboy',
                  ),
                ],
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder recentHeading = find.text('Recent played');
      final Finder trendingHeading = find.text('Trending now');
      expect(recentHeading, findsOneWidget);
      expect(trendingHeading, findsOneWidget);

      final Rect recentPlayedRect = tester.getRect(recentHeading);
      final Rect topSongsRect = tester.getRect(trendingHeading);
      expect(recentPlayedRect.top, lessThan(topSongsRect.top));
      expect(tester.takeException(), isNull);

      // Clearing recent searches removes the section without leaving blank space.
      await tester.tap(find.text('Clear all'));
      await tester.pumpAndSettle();
      expect(recentHeading, findsNothing);
      final Rect trendingAfterClearRect = tester.getRect(trendingHeading);
      expect(trendingAfterClearRect.top, lessThan(topSongsRect.top));
      expect(tester.takeException(), isNull);
    },
  );

  test('TrendingTracksController stale-while-revalidate preserves tracks during background loading and on failure', () async {
    DateTime fakeNow = DateTime(2026, 12, 24, 12, 0);
    final _DiscoverableTrendingProvider provider =
        _DiscoverableTrendingProvider(<OnlineTrackResult>[
          const OnlineTrackResult(
            providerId: OnlineSourceProviders.deezer,
            remoteId: 't-init',
            title: 'Initial Chart Hit',
            artist: 'Chart Artist',
            durationMs: 205000,
            encryptedMediaUrl:
                'deezer::Initial Chart Hit::Chart Artist::205000::1',
          ),
        ]);

    final ProviderContainer container = ProviderContainer(
      overrides: [
        onlineMusicProvider.overrideWithValue(provider),
        trendingClockProvider.overrideWithValue(() => fakeNow),
      ],
    );
    addTearDown(container.dispose);

    final List<OnlineTrackResult> initial = await container.read(
      trendingTracksProvider.future,
    );
    expect(initial.single.title, 'Initial Chart Hit');
    expect(provider.trendingCalls, 1);

    // Fresh data (< 15m) skips refresh silently
    fakeNow = fakeNow.add(const Duration(minutes: 10));
    await container.read(trendingTracksProvider.notifier).refreshIfStale();
    expect(provider.trendingCalls, 1);

    // Past 15m: background refresh stays stale-while-revalidate (no AsyncLoading)
    fakeNow = fakeNow.add(const Duration(minutes: 6));
    final Completer<List<OnlineTrackResult>> gate =
        Completer<List<OnlineTrackResult>>();
    provider.pendingCompleter = gate;
    final Future<void> failingRefresh = container
        .read(trendingTracksProvider.notifier)
        .refreshIfStale();
    final AsyncValue<List<OnlineTrackResult>> whileRefreshing = container.read(
      trendingTracksProvider,
    );
    expect(whileRefreshing.hasValue, isTrue);
    expect(whileRefreshing.isLoading, isFalse);
    expect(whileRefreshing.value?.single.title, 'Initial Chart Hit');

    gate.completeError(StateError('network blip'));
    await failingRefresh;
    final AsyncValue<List<OnlineTrackResult>> afterError = container.read(
      trendingTracksProvider,
    );
    expect(afterError.hasError, isFalse);
    expect(afterError.value?.single.title, 'Initial Chart Hit');
    expect(provider.trendingCalls, 2);

    // Next stale trigger succeeds and updates tracks cleanly
    provider.pendingCompleter = null;
    provider.trendingItems = const <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.deezer,
        remoteId: 't-fresh',
        title: 'Refreshed Chart Hit',
        artist: 'New Star',
        durationMs: 215000,
        encryptedMediaUrl: 'deezer::Refreshed Chart Hit::New Star::215000::2',
      ),
    ];
    await container.read(trendingTracksProvider.notifier).refreshIfStale();
    expect(
      container.read(trendingTracksProvider).value?.single.title,
      'Refreshed Chart Hit',
    );
    expect(provider.trendingCalls, 3);
  });

  testWidgets(
    'SearchScreen auto-refreshes Trending now on AppLifecycleState.resumed after 15m without pull-to-refresh or timer leaks on 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      DateTime fakeNow = DateTime(2026, 12, 24, 12, 0);
      final _DiscoverableTrendingProvider onlineMusic =
          _DiscoverableTrendingProvider(<OnlineTrackResult>[
            const OnlineTrackResult(
              providerId: OnlineSourceProviders.deezer,
              remoteId: 't-1',
              title: 'Morning Top Hit',
              artist: 'First Artist',
              durationMs: 190000,
              encryptedMediaUrl:
                  'deezer::Morning Top Hit::First Artist::190000::1',
            ),
          ]);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await db.close();
      });
      final CloudStorageProvider cloud = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: onlineMusic,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(
              StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
            ),
            onlineMusicProvider.overrideWithValue(onlineMusic),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
            trendingClockProvider.overrideWithValue(() => fakeNow),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RefreshIndicator), findsNothing);
      expect(find.text('Trending now'), findsOneWidget);
      expect(find.text('Morning Top Hit'), findsOneWidget);
      expect(onlineMusic.trendingCalls, 1);

      // Simulate app background -> 16m later -> resume (valid lifecycle sequence)
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      fakeNow = fakeNow.add(const Duration(minutes: 16));
      onlineMusic.trendingItems = const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 't-2',
          title: 'Evening Chart Climber',
          artist: 'Second Artist',
          durationMs: 210000,
          encryptedMediaUrl:
              'deezer::Evening Chart Climber::Second Artist::210000::2',
        ),
      ];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(onlineMusic.trendingCalls, 2);
      expect(onlineMusic.lastForceRefresh, isTrue);
      expect(find.text('Evening Chart Climber'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SearchScreen shows 0ms local Favorites hits immediately on 360x640, merges deduped online results, auto-dismisses suggestions, and hides provider names',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await db.close();
      });

      final Completer<List<OnlineTrackResult>> slowOnline =
          Completer<List<OnlineTrackResult>>();
      final _DelayedSearchProvider delayedProvider =
          _DelayedSearchProvider(slowOnline.future);

      final CloudStorageProvider cloud = _SearchTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: delayedProvider,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      final Track favTrack = await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'fav-101',
          title: 'Starlight Drive',
          artist: 'Nova Pulse',
          album: 'Neon Sky',
          durationMs: 210000,
          encryptedMediaUrl: 'enc-starlight',
        ),
        inLibrary: false,
      );
      await libraryRepo.toggleFavorite(favTrack.id);

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(
              StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
            ),
            onlineMusicProvider.overrideWithValue(delayedProvider),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Type 2+ chars -> instant 0ms local Favorites match appears BEFORE 150ms online search fires!
      await tester.enterText(find.byType(TextField).last, 'starlight');
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('Starlight Drive'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Advance past 150ms debounce and complete online response containing a duplicate Starlight Drive + a new online hit.
      await tester.pump(const Duration(milliseconds: 160));
      slowOnline.complete(const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-starlight',
          title: 'Starlight Drive',
          artist: 'Nova Pulse',
          album: 'Neon Sky',
          durationMs: 210000,
          encryptedMediaUrl: 'deezer::Starlight Drive::Nova Pulse::210000::1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'jio-starlight-2',
          title: 'Starlight Echo',
          artist: 'Velvet Echo',
          album: 'Midnight',
          durationMs: 198000,
          popularityRank: 18000000,
          encryptedMediaUrl: 'enc-starlight-2',
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      // Duplicate is merged cleanly (no double row) and new hit appears
      expect(find.text('Starlight Drive'), findsOneWidget);
      expect(find.text('Starlight Echo'), findsOneWidget);
      // Suggestion chips stay auto-dismissed once live results populate
      expect(find.byType(ActionChip), findsNothing);
      // Online provider names stay 100% hidden
      expect(find.textContaining('JioSaavn'), findsNothing);
      expect(find.textContaining('Deezer'), findsNothing);
      expect(find.textContaining('YouTube'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

class _DelayedSearchProvider extends _FakeOnlineMusicProvider {
  _DelayedSearchProvider(this._page1Future);

  final Future<List<OnlineTrackResult>> _page1Future;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    searchedPages.add((query, page));
    final List<OnlineTrackResult> items = await _page1Future;
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }
}

class _DiscoverableTrendingProvider extends _FakeOnlineMusicProvider
    implements DiscoverableOnlineMusicProvider {
  _DiscoverableTrendingProvider(this.trendingItems);

  List<OnlineTrackResult> trendingItems;
  Completer<List<OnlineTrackResult>>? pendingCompleter;
  int trendingCalls = 0;
  bool? lastForceRefresh;

  @override
  Future<OnlineSuggestionBundle> fetchSuggestionBundle(String query) async =>
      OnlineSuggestionBundle.empty;

  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    trendingCalls += 1;
    lastForceRefresh = forceRefresh;
    final Completer<List<OnlineTrackResult>>? pending = pendingCompleter;
    if (pending != null) {
      return pending.future;
    }
    return trendingItems.take(limit).toList(growable: false);
  }
}
