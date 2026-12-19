import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/widgets/online_track_artwork.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/features/playlists/presentation/playlist_detail_screen.dart';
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

class _PlaylistTestCloudProvider implements CloudStorageProvider {
  final Map<String, String> metadataFiles = <String, String>{};
  final List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'drive-track-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'drive_opener.mp3',
      title: 'Drive Opener',
      durationMs: 180000,
    ),
  ];

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => CloudAudioFile(
    remoteFileId: remoteFileId,
    cloudType: CloudProviderType.googleDrive,
    fileName: '$remoteFileId.mp3',
    title: newTitle,
  );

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

class _PlaylistTestOnlineProvider implements OnlineMusicProvider {
  @override
  String get providerId => 'jiosaavn';

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async => OnlineSearchPage(
    items: const <OnlineTrackResult>[],
    page: page,
    hasMore: false,
    total: 0,
  );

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
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  void clearCache() {}

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/${encryptedMediaUrl}_96.mp4');
}

class _EmptyFilePicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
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
  Duration? lastInitialPosition;
  Duration _position = Duration.zero;

  @override
  bool get playing => _isPlaying;

  @override
  FluteProcessingState get processingState => _state;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  double get speed => 1.0;

  @override
  Duration? get duration => const Duration(minutes: 3);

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
    lastInitialPosition = initialPosition;
    _position = initialPosition ?? Duration.zero;
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _dur.add(const Duration(minutes: 3));
    return const Duration(minutes: 3);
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
    'PlaylistDetailScreen shows online cover artwork + artist name and supports Select & Play + Remove Selected on 360x640',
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

      final _PlaylistTestCloudProvider cloud = _PlaylistTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _PlaylistTestOnlineProvider onlineMusic =
          _PlaylistTestOnlineProvider();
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

      final Track driveTrack = (await libRepo.getTracksForAccount(account.id))
          .single;
      final Track onlineOne = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: 'jiosaavn',
          remoteId: 'js-1',
          title: 'Neon Nights',
          encryptedMediaUrl: 'tok-1',
          durationMs: 200000,
          artist: 'Aria Vox',
          artworkUrl: 'https://c.saavncdn.com/1/neon-500x500.jpg',
        ),
      );
      final Track onlineTwo = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: 'jiosaavn',
          remoteId: 'js-2',
          title: 'Skyline Finale',
          encryptedMediaUrl: 'tok-2',
          durationMs: 215000,
          artist: 'Solaris',
          artworkUrl: 'https://c.saavncdn.com/2/sky-500x500.jpg',
        ),
      );

      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final Playlist playlist = await playlistRepo.createPlaylist(
        name: 'Night Cruise',
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: playlist.id,
        trackId: driveTrack.id,
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: playlist.id,
        trackId: onlineOne.id,
      );
      await playlistRepo.addTrackToPlaylist(
        playlistId: playlist.id,
        trackId: onlineTwo.id,
      );

      final QueueManager queueManager = QueueManager();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: queueManager,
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
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: MaterialApp(
            home: PlaylistDetailScreen(
              playlistId: playlist.id,
              account: account,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Every fixed-extent row renders a 54x54 OnlineTrackArtwork container;
      // specifically the 2 online tracks have non-null artwork URLs while the
      // Drive track uses the fallback icon.
      expect(
        find.descendant(
          of: find.byType(SliverFixedExtentList),
          matching: find.byWidgetPredicate(
            (Widget w) => w is OnlineTrackArtwork && w.artworkUrl != null,
          ),
        ),
        findsNWidgets(2),
      );
      expect(find.text('Drive Opener'), findsOneWidget);
      expect(find.text('Aria Vox • 3:20'), findsOneWidget);
      expect(find.text('Solaris • 3:35'), findsOneWidget);

      // Tapping an online song immediately surfaces bottom MiniPlayerBar with cover artwork
      await tester.tap(find.text('Neon Nights'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(MiniPlayerBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Neon Nights'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.byType(OnlineTrackArtwork),
        ),
        findsOneWidget,
      );

      // Enter Select mode via Playlist Settings -> Select Songs
      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Select Songs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('0 selected'), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(3));
      expect(find.text('Play Selected'), findsOneWidget);
      expect(find.text('Remove Selected'), findsOneWidget);

      // Select Song 1 (Drive Opener) and Song 3 (Skyline Finale) -> Play Selected
      await tester.tap(find.text('Drive Opener'));
      await tester.tap(find.text('Skyline Finale'));
      await tester.pump();
      expect(find.text('2 selected'), findsOneWidget);

      await tester.tap(find.text('Play Selected'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Only selected songs are queued in playlist order & MiniPlayerBar updates cleanly
      expect(queueManager.tracks.map((t) => t.title).toList(), <String>[
        'Drive Opener',
        'Skyline Finale',
      ]);
      expect(
        player.lastLoadedUri.toString(),
        'https://example.com/drive-track-1',
      );
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Drive Opener'),
        ),
        findsOneWidget,
      );
      // Exits selection mode cleanly after Play Selected
      expect(find.byType(Checkbox), findsNothing);

      // Re-enter selection mode via Playlist Settings -> Select Songs, then Select All -> Clear -> pick Neon Nights -> Remove Selected
      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Select Songs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Neon Nights'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);

      await tester.tap(find.text('Select All'));
      await tester.pump();
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('Clear'), findsOneWidget);

      await tester.tap(find.text('Clear'));
      await tester.pump();
      expect(find.text('0 selected'), findsOneWidget);

      await tester.tap(find.text('Neon Nights'));
      await tester.pump();
      expect(find.text('1 selected'), findsOneWidget);

      await tester.tap(find.text('Remove Selected'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Neon Nights'), findsNothing);
      expect(
        cloud.metadataFiles.containsKey(AppConfig.playlistsBackupFileName),
        isTrue,
      );

      // Playlist independence check: playing a track under `'search'` context must keep this playlist showing Play/Resume (not Pause).
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(PlaylistDetailScreen)),
      );
      await container.read(playbackControllerProvider.notifier).playTracks(
        const <PlayableTrack>[
          PlayableTrack(
            trackId: -99,
            cloudType: CloudProviderType.localDevice,
            remoteFileId: 'search-remote-1',
            title: 'External Search Song',
            artist: 'Search Artist',
            durationMs: 180000,
            mimeType: 'audio/mp4',
            sourceType: TrackSourceTypes.online,
            sourceProvider: 'jiosaavn',
            sourceUrl: 'enc-search-1',
          ),
        ],
        queueContextId: 'search',
      );
      await tester.pump();
      expect(find.text('Pause'), findsNothing);
      expect(find.textAnyOf(<String>['Play', 'Resume']), findsOneWidget);

      // Tapping this playlist's Play/Resume button switches activeQueueContextId and shows Pause.
      await tester.tap(find.textAnyOf(<String>['Play', 'Resume']));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        container.read(playbackControllerProvider).activeQueueContextId,
        'playlist:${playlist.id}',
      );
      expect(find.text('Pause'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Smart Resume launches exact song #3 at saved timestamp, 3-state Play/Resume/Pause stays accurate, and MiniPlayerBar hides behind keyboard on PlaylistDetailScreen (360x640)',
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

      final _PlaylistTestCloudProvider cloud = _PlaylistTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _PlaylistTestOnlineProvider onlineProvider =
          _PlaylistTestOnlineProvider();
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(const <StreamLinkResolver>[]);
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
        onlineMusic: onlineProvider,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );

      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final Track t1 = await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'song-1',
          title: 'First Light',
          artist: 'Artist One',
          durationMs: 180000,
          encryptedMediaUrl: 'enc-1',
        ),
      );
      final Track t2 = await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'song-2',
          title: 'Second Wave',
          artist: 'Artist Two',
          durationMs: 190000,
          encryptedMediaUrl: 'enc-2',
        ),
      );
      final Track t3 = await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'song-3',
          title: 'Third Horizon',
          artist: 'Artist Three',
          durationMs: 210000,
          encryptedMediaUrl: 'enc-3',
        ),
      );

      final Playlist playlist = await playlistRepo.createPlaylistWithTracks(
        name: 'Road Trip',
        tracks: <Track>[t1, t2, t3],
        cloudType: account.cloudType,
      );

      final _StubPlayerAdapter player = _StubPlayerAdapter();
      final QueueManager queueManager = QueueManager();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libraryRepo),
        playerAdapter: player,
        queueManager: queueManager,
      );
      addTearDown(handler.dispose);

      Widget buildApp() => ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
          streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
          onlineMusicProvider.overrideWithValue(onlineProvider),
          connectivityServiceProvider.overrideWithValue(_OnlineConnectivity()),
          audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
          audioHandlerProvider.overrideWithValue(handler),
        ],
        child: MaterialApp(
          home: PlaylistDetailScreen(
            playlistId: playlist.id,
            account: account,
          ),
        ),
      );

      // 1. Fresh playlist shows Play (never Resume or Pause).
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Resume'), findsNothing);
      expect(find.text('Pause'), findsNothing);

      // 2. Save Smart Resume state for song #3 at 54s, play unrelated Online Search track,
      // and reopen PlaylistDetailScreen -> must show Resume!
      await playlistRepo.savePlaylistResumeState(
        playlistId: playlist.id,
        trackRemoteFileId: t3.remoteFileId,
        positionMs: 54000,
      );
      await handler.playTracks(
        <PlayableTrack>[
          const PlayableTrack(
            trackId: -501,
            cloudType: CloudProviderType.googleDrive,
            remoteFileId: 'search-other',
            title: 'Other Search Song',
            artist: 'Other Artist',
            durationMs: 200000,
            mimeType: 'audio/mp4',
            sourceType: TrackSourceTypes.online,
            sourceProvider: OnlineSourceProviders.jiosaavn,
            sourceUrl: 'enc-other',
          ),
        ],
        queueContextId: 'search',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Resume'), findsWidgets);
      expect(find.text('Pause'), findsNothing);

      // 3. Tapping Resume launches exact song #3 ('Third Horizon') at 54,000ms (NOT song #1)
      // and flips header button to Pause.
      await tester.tap(find.text('Resume').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(queueManager.currentTrack?.title, 'Third Horizon');
      expect(player.lastLoadedUri.toString(), 'https://aac.saavncdn.com/enc-3_96.mp4');
      expect(player.lastInitialPosition, const Duration(milliseconds: 54000));
      expect(find.text('Pause'), findsOneWidget);

      // 4. Upgraded In-Playlist Search UI + 300px keyboard inset keeps MiniPlayerBar at physical bottom.
      await tester.tap(find.byTooltip('Search Playlist'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.widgetWithText(TextField, 'Find in Road Trip...'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final double miniPlayerTopY =
          tester.getTopLeft(find.byType(MiniPlayerBar)).dy;
      expect(miniPlayerTopY, greaterThan(480.0));

      await tester.enterText(
        find.widgetWithText(TextField, 'Find in Road Trip...'),
        'Second',
      );
      await tester.pump();
      expect(find.text('1 match'), findsOneWidget);
      expect(find.text('Second Wave'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Find in Road Trip...'),
        'zzzznohit',
      );
      await tester.pump();
      expect(find.text('No songs match "zzzznohit"'), findsOneWidget);
      expect(find.text('Clear search'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );
}

extension on CommonFinders {
  Finder textAnyOf(List<String> labels) =>
      find.byWidgetPredicate((Widget w) => w is Text && labels.contains(w.data));
}
