import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/onboarding/presentation/navigation_dock.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/features/player/presentation/now_playing_screen.dart';
import 'package:flute/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:flute/features/search/presentation/artist_album_screen.dart';
import 'package:flute/main.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';

class _TestCloudProvider implements CloudStorageProvider {
  String? savedPlaylistsJson;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;

  @override
  Future<CloudAccountProfile> signIn() async => const CloudAccountProfile(
    providerType: CloudProviderType.googleDrive,
    accountId: 'user-ui',
    email: 'ui@flute.test',
    rootFolderId: 'folder-ui',
  );

  @override
  Future<void> signOut() async {}

  @override
  Future<String> ensureRootFolder() async => 'folder-ui';

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {
    savedPlaylistsJson = jsonContent;
  }

  @override
  Future<String?> loadMetadataFile({required String fileName}) async =>
      savedPlaylistsJson;

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => throw UnimplementedError();

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: 1000);
}

class _TestMultiSourceProvider implements OnlineMusicProvider {
  final List<(String query, OnlineSearchSourceFilter filter)> searchCalls =
      <(String, OnlineSearchSourceFilter)>[];

  @override
  String get providerId => 'aggregated';

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      <String>['$query Live', '$query Acoustic'];

  @override
  void clearCache() {}

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async {
    return const <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'alt-jio-1',
        title: 'Midnight Horizon',
        artist: 'Aria Vox',
        durationMs: 215000,
        encryptedMediaUrl: 'enc-alt-jio-1',
      ),
    ];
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
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/${encryptedMediaUrl}_96.mp4');

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    searchCalls.add((query, sourceFilter));
    if (query.toLowerCase().contains('junk')) {
      return OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
    }

    const OnlineTrackResult jio = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'js-horizon',
      title: 'Midnight Horizon',
      artist: 'Aria Vox',
      durationMs: 215000,
      encryptedMediaUrl: 'enc-horizon',
    );
    const OnlineTrackResult yt = OnlineTrackResult(
      providerId: OnlineSourceProviders.youtube,
      remoteId: 'yt-aurora',
      title: 'Aurora Live',
      artist: 'Neon Lights',
      durationMs: 200000,
      encryptedMediaUrl: 'https://www.youtube.com/watch?v=yt-aurora',
    );

    final List<OnlineTrackResult> items = switch (sourceFilter) {
      OnlineSearchSourceFilter.all => const <OnlineTrackResult>[jio, yt],
      OnlineSearchSourceFilter.jiosaavn => const <OnlineTrackResult>[jio],
      OnlineSearchSourceFilter.youtube => const <OnlineTrackResult>[yt],
    };
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async {
    if (rawUrl.contains('playlist?list=')) {
      return const PastedPlaylistLink(
        OnlinePlaylistImportResult(
          playlistTitle: 'Roadtrip Mix',
          sourceUrl: 'https://www.youtube.com/playlist?list=PLroadtrip',
          tracks: <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.youtube,
              remoteId: 'pl-yt-1',
              title: 'Highway Dawn',
              artist: 'Indie Crew',
              durationMs: 195000,
              encryptedMediaUrl: 'https://www.youtube.com/watch?v=pl-yt-1',
            ),
          ],
        ),
      );
    }
    return const PastedSingleTrackLink(
      OnlineTrackResult(
        providerId: OnlineSourceProviders.directUrl,
        remoteId: 'url_test123',
        title: 'Direct Synthwave',
        encryptedMediaUrl: 'https://cdn.example.com/Direct%20Synthwave.mp3',
      ),
    );
  }
}

class _TestPlayerAdapter implements AudioPlayerAdapter {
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
  Duration _position = Duration.zero;
  final List<Duration> seekCalls = <Duration>[];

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
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _dur.add(duration);
    return duration;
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
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    _position = position;
    _pos.add(position);
  }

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

class _OnlineConn implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

void main() {
  testWidgets(
    'Search source chips, strict empty state CTA, Paste Link import, and Now Playing Lyrics/Equalizer/Speed work cleanly on 360x640',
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

      final _TestCloudProvider cloud = _TestCloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _TestMultiSourceProvider onlineProvider =
          _TestMultiSourceProvider();
      final LrclibLyricsService lyricsService = LrclibLyricsService(
        httpClientFactory: () => MockClient((http.Request req) async {
          return http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Midnight Horizon',
              'artistName': 'Aria Vox',
              'duration': 215,
              'syncedLyrics': '[00:42.00] Neon horizon shines tonight\n[01:05.00] Drift into starlight',
            }),
            200,
          );
        }),
      );

      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: onlineProvider,
      );
      await libRepo.connectAccount(CloudProviderType.googleDrive);

      final _TestPlayerAdapter player = _TestPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            onlineMusicProvider.overrideWithValue(onlineProvider),
            lrclibLyricsServiceProvider.overrideWithValue(lyricsService),
            connectivityServiceProvider.overrideWithValue(_OnlineConn()),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Go to Search tab
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();

      // Enter query -> sees clean global results WITHOUT source chips or provider badges
      await tester.enterText(find.byType(TextField), 'Horizon');
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      expect(find.text('Midnight Horizon'), findsOneWidget);
      expect(find.text('Aurora Live'), findsOneWidget);
      expect(find.text('JioSaavn'), findsNothing);
      expect(find.text('YouTube'), findsNothing);

      // Search junk -> shows honest "No matching songs found"
      await tester.enterText(find.byType(TextField), 'junkxyz');
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      expect(find.text('No matching songs found'), findsOneWidget);
      expect(find.text('Open Library'), findsNothing);
      expect(find.text('Paste Link'), findsOneWidget);

      // Paste Link YouTube playlist import -> creates playlist in Drift
      await tester.tap(find.byTooltip('Paste Link'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'https://www.youtube.com/playlist?list=PLroadtrip',
      );
      await tester.tap(find.text('Open Link'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Imported 1 songs into "Roadtrip Mix"'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 100));

      // Search Horizon again, play Midnight Horizon, open Now Playing
      await tester.enterText(find.byType(TextField), 'Horizon');
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      await tester.tap(find.text('Midnight Horizon'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(MiniPlayerBar), findsOneWidget);

      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // Open Cinematic Full-Screen Lyrics via Lyrics card -> tap seeks to 42s!
      await tester.ensureVisible(find.text('Lyrics'));
      await tester.tap(find.text('Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('Neon horizon shines tonight'), findsOneWidget);
      await tester.tap(find.text('Neon horizon shines tonight'));
      await tester.pump();
      expect(player.seekCalls, contains(const Duration(seconds: 42)));
      await tester.tap(find.byTooltip('Close Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Verify Equalizer & Vibe Tuner & A-B Loop clutter removed, scroll top bar back into view & open ••• -> Playback Speed
      expect(find.text('Equalizer'), findsNothing);
      expect(find.text('Vibe Tuner'), findsNothing);
      expect(find.text('A–B Loop'), findsNothing);

      final Finder nowPlayingMoreOptions = find.descendant(
        of: find.byType(NowPlayingScreen),
        matching: find.byTooltip('More options'),
      );
      await tester.ensureVisible(nowPlayingMoreOptions);
      await tester.pump();
      await tester.tap(nowPlayingMoreOptions);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Playback Speed'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('0.85x'), findsOneWidget);
      expect(find.text('1.15x'), findsOneWidget);
      expect(find.text('1.25x'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PlaylistDetailScreen filters via search bar, swaps stream via Find Alternate Source, and handles swipe Play Next / Remove on 360x640',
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

      final _TestCloudProvider cloud = _TestCloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _TestMultiSourceProvider onlineProvider =
          _TestMultiSourceProvider();

      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: onlineProvider,
      );
      final PlaylistRepository plRepo = PlaylistRepository(
        database: db,
        registry: registry,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      final Track t1 = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'yt-h1',
          title: 'Midnight Horizon',
          artist: 'Aria Vox',
          durationMs: 215000,
          encryptedMediaUrl: 'https://www.youtube.com/watch?v=yt-h1',
        ),
      );
      final Track t2 = await libRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-starlight',
          title: 'Starlight Pulse',
          artist: 'Synth Wave',
          durationMs: 185000,
          encryptedMediaUrl: 'enc-starlight',
        ),
      );
      final Playlist pl = await plRepo.createPlaylistWithTracks(
        name: 'Synth Mix',
        tracks: <Track>[t1, t2],
        cloudType: account.cloudType,
      );

      final _TestPlayerAdapter player = _TestPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            onlineMusicProvider.overrideWithValue(onlineProvider),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: MaterialApp(
            home: PlaylistDetailScreen(playlistId: pl.id, account: account),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Tap Search Playlist capsule and filter down to Starlight Pulse
      await tester.tap(find.byTooltip('Search Playlist'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search in this playlist'),
        'Starlight',
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('1 of 2 songs'), findsOneWidget);
      expect(find.text('Starlight Pulse'), findsOneWidget);
      expect(find.text('Midnight Horizon'), findsNothing);

      await tester.tap(find.byTooltip('Clear playlist search'));
      await tester.pump();
      expect(find.text('Midnight Horizon'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // 2. Find Alternate Source swaps Midnight Horizon's YouTube stream -> JioSaavn
      await tester.tap(find.byTooltip('Playlist song options').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Find Alternate Source'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Flute • Aria Vox'), findsOneWidget);
      await tester.tap(find.textContaining('Flute • Aria Vox'));
      await tester.pumpAndSettle();
      expect(find.text('Swapped stream to Flute'), findsOneWidget);

      // 3. Swipe Left on Starlight Pulse removes from playlist
      await tester.drag(find.text('Starlight Pulse'), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('Starlight Pulse'), findsNothing);

      expect(tester.takeException(), isNull);
    },
  );

  test('NowPlayingScreen.parseArtists parses multi-artist credits cleanly', () {
    expect(NowPlayingScreen.parseArtists('Arijit Singh - Topic'), <String>[
      'Arijit Singh',
    ]);
    expect(
      NowPlayingScreen.parseArtists('Arijit Singh, Shilpa Rao feat. Pritam'),
      <String>['Arijit Singh', 'Shilpa Rao', 'Pritam'],
    );
    expect(
      NowPlayingScreen.parseArtists('Anirudh & Jonita Gandhi ft. Brodha V'),
      <String>['Anirudh', 'Jonita Gandhi', 'Brodha V'],
    );
    expect(NowPlayingScreen.parseArtists('Unknown Artist'), isEmpty);
    expect(
      NowPlayingScreen.parseArtists('Arijit Singh, Unknown Artist'),
      <String>['Arijit Singh'],
    );
  });

  testWidgets(
    'NowPlayingScreen tappable artist navigates cleanly on 360x640, shows picker for multi-artist, ignores Unknown Artist, and NavigationDock has zero BackdropFilter',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final _TestCloudProvider cloudProvider = _TestCloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloudProvider],
      );
      final _TestMultiSourceProvider onlineProvider =
          _TestMultiSourceProvider();
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: onlineProvider,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final _TestPlayerAdapter player = _TestPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );

      int trackCounter = 0;
      Future<void> pumpNowPlayingWithArtist(String artist) async {
        trackCounter += 1;
        final Track saved = await libRepo.addOnlineTrack(
          cloudAccountId: account.id,
          cloudType: account.cloudType,
          track: OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'single-$trackCounter',
            title: 'Midnight Horizon',
            artist: artist,
            album: 'Singles',
            durationMs: 215000,
            encryptedMediaUrl: 'enc-horizon-$trackCounter',
          ),
        );
        await handler.playTracks(<PlayableTrack>[
          PlayableTrack.fromTrack(saved),
        ]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              cloudProviderRegistryProvider.overrideWithValue(registry),
              onlineMusicProvider.overrideWithValue(onlineProvider),
              lrclibLyricsServiceProvider.overrideWithValue(
                LrclibLyricsService(
                  httpClientFactory: () => MockClient(
                    (http.Request _) async => http.Response('[]', 404),
                  ),
                ),
              ),
              audioHandlerProvider.overrideWith((Ref ref) {
                ref.onDispose(handler.dispose);
                return handler;
              }),
            ],
            child: const MaterialApp(home: NowPlayingScreen()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
      }

      // 1. Single artist -> direct navigation to ArtistAlbumScreen + docked MiniPlayerBar
      await pumpNowPlayingWithArtist('Aria Vox');
      final Finder artistButton = find.byKey(
        const ValueKey<String>('now_playing_artist_button'),
      );
      expect(artistButton, findsOneWidget);
      await tester.ensureVisible(artistButton);
      await tester.tap(artistButton);
      await tester.pumpAndSettle();

      expect(find.byType(ArtistAlbumScreen), findsOneWidget);
      expect(find.text('Top Tracks'), findsOneWidget);
      expect(find.byType(MiniPlayerBar), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Navigate back cleanly to NowPlayingScreen
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(NowPlayingScreen), findsOneWidget);

      // 2. Multi-artist -> compact bottom sheet picker -> choose specific artist
      await pumpNowPlayingWithArtist('Arijit Singh, Shilpa Rao feat. Pritam');
      await tester.tap(artistButton);
      await tester.pumpAndSettle();
      expect(find.text('Artists'), findsOneWidget);
      expect(find.text('Arijit Singh'), findsOneWidget);
      expect(find.text('Shilpa Rao'), findsOneWidget);
      expect(find.text('Pritam'), findsOneWidget);
      await tester.tap(find.text('Shilpa Rao'));
      await tester.pumpAndSettle();
      expect(find.byType(ArtistAlbumScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ArtistAlbumScreen),
          matching: find.text('Shilpa Rao'),
        ),
        findsAtLeastNWidgets(1),
      );
      expect(tester.takeException(), isNull);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // 3. Unknown Artist -> non-tappable
      await pumpNowPlayingWithArtist('Unknown Artist');
      expect(artistButton, findsNothing);
      expect(find.text('Unknown Artist'), findsOneWidget);
      await tester.tap(find.text('Unknown Artist'));
      await tester.pumpAndSettle();
      expect(find.byType(ArtistAlbumScreen), findsNothing);
      expect(tester.takeException(), isNull);

      // 4. NavigationDock has zero BackdropFilter descendants
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: NavigationDock(selectedIndex: 0, onSelect: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(NavigationDock),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
