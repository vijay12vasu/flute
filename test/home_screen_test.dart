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
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/home/presentation/home_screen.dart';
import 'package:flute/features/home/presentation/mood_detail_screen.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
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

class _RedesignCloudProvider implements CloudStorageProvider {
  _RedesignCloudProvider(this.remoteFiles);

  final List<CloudAudioFile> remoteFiles;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {}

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
  Future<String?> loadMetadataFile({required String fileName}) async => null;

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {}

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

class _MoodOnlineMusicProvider implements OnlineMusicProvider {
  final List<String> searchedQueries = <String>[];

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 20,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    searchedQueries.add(query);
    if (query.toLowerCase().contains('best songs')) {
      return const OnlineSearchPage(
        items: <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'search-only-77',
            title: 'Playlist Only Search Hit',
            artist: 'Luna Echo',
            album: 'Night Drive',
            durationMs: 185000,
            encryptedMediaUrl: 'enc-search-only-77',
          ),
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'fresh-sky-1',
            title: 'Fresh Sky Anthem',
            artist: 'Luna Echo',
            album: 'Skyward',
            durationMs: 204000,
            encryptedMediaUrl: 'enc-fresh-sky-1',
          ),
        ],
        page: 1,
        hasMore: false,
        total: 2,
      );
    }
    return const OnlineSearchPage(
      items: <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'chill-1',
          title: 'Chill Sunset Breeze',
          artist: 'LoFi Collective',
          album: 'Evening Tape',
          durationMs: 195000,
          encryptedMediaUrl: 'enc-chill-1',
        ),
      ],
      page: 1,
      hasMore: false,
      total: 1,
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[
    Uri.parse('https://aac.saavncdn.com/$encryptedMediaUrl.mp4'),
  ];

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
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/$encryptedMediaUrl.mp4');

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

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

  bool _isPlaying = false;
  FluteProcessingState _state = FluteProcessingState.idle;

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
  Duration? get duration => const Duration(minutes: 3, seconds: 15);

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
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _dur.add(const Duration(minutes: 3, seconds: 15));
    return const Duration(minutes: 3, seconds: 15);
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
    'Home greeting stays above the first Quick Pick at 412x915 and 360x640',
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
      final _RedesignCloudProvider cloud = _RedesignCloudProvider(
        const <CloudAudioFile>[],
      );
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final _MoodOnlineMusicProvider onlineMusic = _MoodOnlineMusicProvider();
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await playlistRepo.createPlaylist(name: 'Geometry Mix');
      final FluteAudioHandler handler = FluteAudioHandler(
        playerAdapter: _StubPlayerAdapter(),
        queueManager: QueueManager(),
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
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
          child: MaterialApp(
            home: Scaffold(
              body: HomeScreen(
                account: account,
                onOpenSearch: () {},
                onOpenPlaylists: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Quick picks'), findsOneWidget);
      final Finder firstCard = find
          .descendant(
            of: find.byType(SliverGrid).first,
            matching: find.byType(RepaintBoundary),
          )
          .first;
      expect(firstCard, findsOneWidget);

      for (final Size size in <Size>[
        const Size(412, 915),
        const Size(360, 640),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final Rect greetingRect = tester.getRect(find.textContaining('Good '));
        final Rect cardRect = tester.getRect(firstCard);
        expect(greetingRect.bottom, lessThanOrEqualTo(cardRect.top));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Home & 3-tab shell: Quick Picks, Mood Mixes, and Playlists render on 360x640',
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

      final _RedesignCloudProvider cloud = _RedesignCloudProvider(
        const <CloudAudioFile>[
          CloudAudioFile(
            remoteFileId: 'drive-vault-1',
            cloudType: CloudProviderType.googleDrive,
            fileName: 'aurora_drive.mp3',
            title: 'Aurora Drive Song',
            durationMs: 210000,
          ),
        ],
      );
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final _MoodOnlineMusicProvider onlineMusic = _MoodOnlineMusicProvider();
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineMusic,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );

      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libraryRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      final Track driveTrack = (await libraryRepo.getAllAccountTracks(
        account.id,
      )).single;
      await libraryRepo.toggleFavorite(driveTrack.id);

      // Pasted direct URL -> appears in Library Vault
      await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.directUrl,
          remoteId: 'direct-vault-1',
          title: 'Vault Direct Track',
          encryptedMediaUrl: 'https://cdn.example.com/vault_direct_track.mp3',
          durationMs: 180000,
        ),
        inLibrary: true,
      );

      // Online search track added to a playlist -> strictly excluded from Library
      final Track playlistOnlyTrack = await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'search-only-77',
          title: 'Playlist Only Search Hit',
          artist: 'Luna Echo',
          durationMs: 185000,
          encryptedMediaUrl: 'enc-search-only-77',
        ),
        inLibrary: false,
      );
      final Playlist mix = await playlistRepo.createPlaylist(
        name: 'Night Drive',
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: mix.id,
        trackId: playlistOnlyTrack.id,
      );

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        playerAdapter: player,
        queueManager: QueueManager(),
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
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

      // Home screen elements render cleanly on 360x640
      expect(find.textContaining('Good '), findsOneWidget);
      expect(find.text('Personal Cloud'), findsOneWidget);
      expect(find.text('Build a Mix'), findsNothing);
      expect(find.text('Sync Drive'), findsNothing);
      expect(find.text('Sync Backup'), findsNothing);
      expect(
        find.text('Search songs, movies, or paste link...'),
        findsOneWidget,
      );
      expect(find.text('Quick picks'), findsOneWidget);
      expect(find.text('Night Drive'), findsWidgets);
      expect(find.text('Explore moods'), findsOneWidget);
      expect(find.text('Chill'), findsOneWidget);
      expect(find.text('Workout'), findsOneWidget);
      final Finder homeScrollable = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Suggested for you'),
        160,
        scrollable: homeScrollable,
      );
      expect(find.text('Suggested for you'), findsOneWidget);
      expect(find.text('Based on Luna Echo'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Fresh Sky Anthem'),
        120,
        scrollable: homeScrollable,
      );
      final Finder suggestedList = find.byKey(
        const ValueKey<String>('home_suggested_list'),
      );
      expect(
        find.descendant(
          of: suggestedList,
          matching: find.text('Fresh Sky Anthem'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: suggestedList,
          matching: find.text('Playlist Only Search Hit'),
        ),
        findsNothing,
      );

      await tester.scrollUntilVisible(
        find.text('Jump back in'),
        160,
        scrollable: homeScrollable,
      );
      expect(find.text('Jump back in'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Chill'),
        -160,
        scrollable: homeScrollable,
      );
      await tester.ensureVisible(find.text('Chill'));
      await tester.pumpAndSettle();

      // Tapping Mood chip navigates to MoodDetailScreen WITHOUT auto-playing
      await tester.tap(find.text('Chill'));
      await tester.pumpAndSettle();
      expect(find.byType(MoodDetailScreen), findsOneWidget);
      expect(find.text('Chill Sunset Breeze'), findsOneWidget);
      expect(player.playing, isFalse);
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Chill Sunset Breeze'),
        ),
        findsNothing,
      );

      // Tapping Play All starts the mood queue with MiniPlayerBar docked cleanly
      await tester.tap(find.text('Play All'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.playing, isTrue);
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Chill Sunset Breeze'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(MoodDetailScreen), findsNothing);

      // 1-tap search bar switches to Search tab
      await tester.drag(homeScrollable, const Offset(0, 500));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.text('Search songs, movies, or paste link...'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search songs, movies, or paste link...'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(SearchScreen), findsOneWidget);

      // 3-tab dock has Home, Search, Playlists (no Library tab)
      final Finder dock = find.byKey(
        const ValueKey<String>('flute_navigation_dock'),
      );
      expect(
        find.descendant(of: dock, matching: find.text('Library')),
        findsNothing,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Playlists')),
        findsOneWidget,
      );

      // Switch to Playlists tab cleanly
      await tester.tap(
        find.descendant(of: dock, matching: find.text('Playlists')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Favorites'), findsOneWidget);
      expect(find.byTooltip('Account & Settings'), findsWidgets);
      expect(find.text('Build a Mix'), findsNothing);
      expect(find.text('Sync Cloud Library'), findsNothing);
      expect(find.text('Backup Playlists & Favorites'), findsNothing);
      expect(find.text('Restore Backup (flute_backup.json)'), findsNothing);

      expect(tester.takeException(), isNull);
    },
  );
}
