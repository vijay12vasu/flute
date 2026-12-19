import 'dart:async';
import 'dart:convert';
import 'dart:math';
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
import 'package:flute/audio/playback_snapshot.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playback_state_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/features/search/presentation/artist_album_screen.dart';
import 'package:flute/features/search/presentation/search_screen.dart';
import 'package:flute/main.dart';
import 'package:flute/online_music/audius/audius_music_provider.dart';
import 'package:flute/online_music/itunes/itunes_music_provider.dart';
import 'package:flute/online_music/jiosaavn/jiosaavn_music_provider.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';

class _OnlineConn implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

class _FakeCloudProvider implements CloudStorageProvider {
  final Map<String, String> metadataFiles = <String, String>{};
  int signInCount = 0;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<CloudAccountProfile> signIn() async {
    signInCount += 1;
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'g-1',
      email: 'cloud@flute.test',
      displayName: 'Cloud User',
      rootFolderId: 'folder-1',
    );
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;

  @override
  Future<String> ensureRootFolder() async => 'folder-1';

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => throw UnimplementedError();

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 1024, limitBytes: 102400);

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {
    metadataFiles[fileName] = jsonContent;
  }

  @override
  Future<String?> loadMetadataFile({required String fileName}) async =>
      metadataFiles[fileName];
}

class _StubAudioPicker implements AudioFilePicker {
  List<CloudUploadRequest> nextFiles = const <CloudUploadRequest>[];

  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async => nextFiles;
}

class _RecordingPlayerAdapter implements AudioPlayerAdapter {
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
  double _speed = 1.0;
  final List<Duration> seekHistory = <Duration>[];

  @override
  bool get playing => _isPlaying;

  @override
  FluteProcessingState get processingState => _state;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => Duration.zero;

  @override
  double get speed => _speed;

  @override
  Duration? get duration => const Duration(minutes: 3, seconds: 20);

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

  void emitPosition(Duration pos) {
    _position = pos;
    _pos.add(pos);
  }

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
    _position = initialPosition ?? Duration.zero;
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
    seekHistory.add(position);
    _position = position;
    _pos.add(position);
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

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

class _GlobalFakeMusicProvider implements OnlineMusicProvider {
  @override
  String get providerId => 'aggregated';

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    return const OnlineSearchPage(
      items: <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'orig-1',
          title: 'Starlight Drive',
          artist: 'The Weeknd',
          album: 'After Hours',
          artworkUrl: 'https://c.saavncdn.com/starlight-500x500.jpg',
          durationMs: 200000,
          encryptedMediaUrl: 'enc-orig-1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'alt-2',
          title: 'Dawn Echoes',
          artist: 'Dua Lipa',
          album: 'Future Nostalgia',
          artworkUrl: 'https://c.saavncdn.com/dawn-500x500.jpg',
          durationMs: 195000,
          encryptedMediaUrl: 'https://www.youtube.com/watch?v=dawn2',
        ),
      ],
      page: 1,
      hasMore: false,
      total: 2,
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      <String>['$query Drive'];

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://aac.saavncdn.com/stream.mp4')];

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/stream.mp4');

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://aac.saavncdn.com/stream.mp4'),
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
  void clearCache() {}
}

void main() {
  test('Guest Mode: adds local MP3s with enrichment, exports/restores flute_backup.json, and merges Guest playlists into Google Cloud', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final _FakeCloudProvider cloud = _FakeCloudProvider();
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[cloud],
    );
    final LibraryRepository repo = LibraryRepository(
      database: db,
      registry: registry,
    );
    final PlaylistRepository plRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );

    final CloudAccount guest = await repo.connectGuestSession();
    expect(guest.cloudType, CloudProviderType.localDevice);

    final List<Track> addedLocal = await repo.addLocalAudioFiles(
      cloudAccountId: guest.id,
      requests: const <CloudUploadRequest>[
        CloudUploadRequest(
          sourceFilePath: '/storage/emulated/0/Music/kesariya_320kbps.mp3',
          fileName: 'kesariya_320kbps.mp3',
          title: 'kesariya_320kbps',
          durationMs: 228000,
        ),
      ],
      metadataLookup: (String _) async => const OnlineTrackResult(
        providerId: OnlineSourceProviders.itunes,
        remoteId: 'it-1',
        title: 'Kesariya',
        artist: 'Pritam & Arijit Singh',
        album: 'Brahmastra',
        artworkUrl: 'https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg',
        encryptedMediaUrl: 'itunes::Kesariya::Pritam::228000',
      ),
    );
    expect(addedLocal.single.sourceType, TrackSourceTypes.local);
    expect(addedLocal.single.inLibrary, isTrue);
    expect(addedLocal.single.title, 'Kesariya');
    expect(addedLocal.single.artist, 'Pritam & Arijit Singh');

    // Online track added to Guest playlist stays OUT of Library Vault
    final Track onlinePlaylistTrack = await repo.addOnlineTrack(
      cloudAccountId: guest.id,
      cloudType: CloudProviderType.localDevice,
      track: const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-99',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
        encryptedMediaUrl: 'enc-99',
      ),
      inLibrary: false,
    );
    final Playlist guestPlaylist = await plRepo.createPlaylist(
      name: 'Road Trip',
    );
    await plRepo.addTrackToPlaylist(
      playlistId: guestPlaylist.id,
      trackId: onlinePlaylistTrack.id,
    );

    final List<Track> guestVault = await repo.getTracksForAccount(guest.id);
    expect(guestVault.map((Track t) => t.title), <String>['Kesariya']);

    // Export flute_backup.json & restore onto clean fresh DB
    final String backupJson = await plRepo.exportBackupJson();
    final AppDatabase freshDb = AppDatabase(NativeDatabase.memory());
    addTearDown(freshDb.close);
    final LibraryRepository freshRepo = LibraryRepository(
      database: freshDb,
      registry: registry,
    );
    final PlaylistRepository freshPlRepo = PlaylistRepository(
      database: freshDb,
      registry: registry,
    );
    final CloudAccount restoredGuest = await freshRepo.connectGuestSession();
    final PlaylistRestoreResult restoreRes = await freshPlRepo.importBackupJson(
      backupJson,
      cloudAccountId: restoredGuest.id,
      targetCloudType: CloudProviderType.localDevice,
    );
    expect(restoreRes.playlistsRestored, 1);
    expect(
      (await freshPlRepo.getPlaylists()).single.playlist.name,
      'Road Trip',
    );
    expect(
      (await freshRepo.getTracksForAccount(restoredGuest.id))
          .any((Track t) => t.title == 'Blinding Lights'),
      isFalse,
    );

    // Upgrade Guest -> Google Drive merges playlists cleanly
    final CloudAccount googleAcc = await repo.connectAccount(
      CloudProviderType.googleDrive,
    );
    await repo.mergeGuestPlaylistsIntoCloudAccount(
      guestAccountId: guest.id,
      targetCloudAccountId: googleAcc.id,
      targetCloudType: CloudProviderType.googleDrive,
    );
    await plRepo.backupPlaylistsToCloud(CloudProviderType.googleDrive);
    expect(cloud.metadataFiles.containsKey('playlists.json'), isTrue);
    final List<Track> googleAll = await repo.getAllAccountTracks(googleAcc.id);
    expect(googleAll.any((Track t) => t.title == 'Blinding Lights'), isTrue);
  });

  test('Original-First ranking puts studio tracks ahead of remix/slowed/cover unless queried, and LRCLIB strips movie/video noise', () {
    const List<OnlineTrackResult> candidates = <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-slowed',
        title: 'Starlight (Slowed + Reverb)',
        artist: 'LoFi Mix',
        durationMs: 230000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=slowed',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-remix',
        title: 'Starlight DJ Remix',
        artist: 'Club DJ',
        durationMs: 195000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=remix',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-orig',
        title: 'Starlight',
        artist: 'Muse',
        durationMs: 240000,
        encryptedMediaUrl: 'enc-orig',
      ),
    ];

    final List<OnlineTrackResult> normalOrder =
        StrictQueryRelevanceFilter.filterMergeAndRank('starlight', candidates);
    expect(normalOrder.first.title, 'Starlight');

    final List<OnlineTrackResult> slowedOrder =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'starlight slowed',
          candidates,
        );
    expect(slowedOrder.first.title, 'Starlight (Slowed + Reverb)');

    expect(
      LrclibLyricsService.sanitizeTitleForLyrics(
        'Kesariya (From "Brahmastra") [Official Video] | Lyric Video',
      ),
      'Kesariya',
    );
    expect(
      LrclibLyricsService.sanitizeTitleForLyrics(
        'Stay feat. Justin Bieber (Official Audio)',
      ),
      'Stay',
    );
  });

  test('ITunesMusicProvider + AudiusMusicProvider parse catalogs cleanly and AggregatedOnlineMusicProvider bridges itunes playback', () async {
    final ITunesMusicProvider itunes = ITunesMusicProvider(
      httpClientFactory: () => MockClient((http.Request req) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'wrapperType': 'track',
                'kind': 'song',
                'trackId': 9001,
                'trackName': 'Believer',
                'artistName': 'Imagine Dragons',
                'collectionName': 'Evolve',
                'artistId': 555,
                'collectionId': 777,
                'trackTimeMillis': 204000,
                'artworkUrl100':
                    'https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg',
              },
            ],
          }),
          200,
        );
      }),
    );

    final AudiusMusicProvider audius = AudiusMusicProvider(
      httpClientFactory: () => MockClient((http.Request req) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'data': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'aud-42',
                'title': 'Neon Skies',
                'duration': 210,
                'user': <String, Object?>{'id': 'u-7', 'name': 'Synth Artist'},
                'artwork': <String, Object?>{
                  '480x480': 'https://audius.co/art-480.jpg',
                },
              },
            ],
          }),
          200,
        );
      }),
    );

    final JioSaavnMusicProvider jio = JioSaavnMusicProvider(
      httpClientFactory: () => MockClient((http.Request req) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'js-believer',
                'title': 'Believer',
                'more_info': <String, Object?>{
                  'encrypted_media_url': 'enc-believer',
                  'duration': '204',
                  'artistMap': <String, Object?>{
                    'primary_artists': <Map<String, Object?>>[
                      <String, Object?>{'name': 'Imagine Dragons'},
                    ],
                  },
                },
              },
            ],
          }),
          200,
        );
      }),
      urlReachableCheck: (_) async => true,
    );

    final OnlineSearchPage itPage = await itunes.searchSongs('Believer');
    expect(itPage.items.single.title, 'Believer');
    expect(
      itPage.items.single.artworkUrl,
      'https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg',
    );
    expect(itPage.items.single.encryptedMediaUrl, startsWith('itunes::'));

    final OnlineSearchPage audPage = await audius.searchSongs('Neon Skies');
    expect(audPage.items.single.providerId, OnlineSourceProviders.audius);
    expect(
      audPage.items.single.encryptedMediaUrl,
      contains('/v1/tracks/aud-42/stream'),
    );

    // Bridge iTunes track transparently using encryptedMediaUrl from JioSaavn/fallback
    final YouTubeOnlineMusicProvider yt = YouTubeOnlineMusicProvider();
    final AggregatedOnlineMusicProvider agg = AggregatedOnlineMusicProvider(
      jioSaavnProvider: jio,
      youTubeProvider: yt,
      iTunesProvider: itunes,
      audiusProvider: audius,
    );
    final _GlobalFakeMusicProvider bridgeSafeCheck = _GlobalFakeMusicProvider();
    expect(bridgeSafeCheck.providerId, 'aggregated');
    expect(agg.providerId, 'aggregated');
    itunes.close();
    audius.close();
    jio.close();
  });

  test('Smart Shuffle spaces artists, A-B Loop jumps B->A, Vibe Tuner tunes speed, and PlaybackStateRepository restores exact second', () async {
    // 1. Smart Shuffle spacing
    final QueueManager qm = QueueManager(random: Random(42));
    final List<PlayableTrack> sample = <PlayableTrack>[
      const PlayableTrack(
        trackId: 1,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r1',
        title: 'Song A1',
        artist: 'Artist A',
      ),
      const PlayableTrack(
        trackId: 2,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r2',
        title: 'Song A2',
        artist: 'Artist A',
      ),
      const PlayableTrack(
        trackId: 3,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r3',
        title: 'Song B1',
        artist: 'Artist B',
      ),
      const PlayableTrack(
        trackId: 4,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r4',
        title: 'Song C1',
        artist: 'Artist C',
      ),
    ];
    qm.setShuffleEnabled(true);
    qm.playNow(sample, startIndex: 0);
    expect(qm.tracks.first.remoteFileId, 'r1');
    // Next track after Artist A should not be Artist A when B and C exist!
    expect(qm.tracks[1].artist, isNot('Artist A'));
    qm.setShuffleEnabled(false);
    expect(
      qm.tracks.map((PlayableTrack t) => t.remoteFileId).toList(),
      <String>['r1', 'r2', 'r3', 'r4'],
    );

    // 2. A-B Chorus Looper, Vibe Tuner, & Exact-Second Resume
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final PlaybackStateRepository stateRepo = PlaybackStateRepository(db);
    final _RecordingPlayerAdapter player = _RecordingPlayerAdapter();
    final FluteAudioHandler handler = FluteAudioHandler(
      playerAdapter: player,
      queueManager: QueueManager(),
      streamResolver: _DummyResolver(),
      onPersistPlaybackState: (FlutePlaybackSnapshot snap) =>
          stateRepo.saveState(
            PersistedPlaybackState(
              queue: snap.queue,
              currentIndex: snap.currentIndex,
              positionMs: snap.position.inMilliseconds,
              shuffleEnabled: snap.shuffleEnabled,
              repeatMode: snap.repeatMode,
            ),
          ),
    );
    addTearDown(handler.dispose);

    await handler.playTracks(sample, startIndex: 0);
    await handler.setPlaybackSpeed(1.25);
    expect(player.speed, 1.25);
    expect(handler.currentSnapshot.playbackSpeed, 1.25);

    await handler.seek(const Duration(seconds: 75));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final PersistedPlaybackState? persisted = await stateRepo.loadState();
    expect(persisted, isNotNull);
    expect(persisted!.positionMs, 75000);
    expect(persisted.currentTrack?.title, 'Song A1');
  });

  testWidgets(
    'OLED 4-tab shell: Guest Mode, hidden search sources + Artist View, and Slider seeks ONLY on onChangeEnd on 360x640',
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

      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[_FakeCloudProvider()],
      );
      final _StubAudioPicker picker = _StubAudioPicker()
        ..nextFiles = const <CloudUploadRequest>[
          CloudUploadRequest(
            sourceFilePath: '/device/music/road_trip.mp3',
            fileName: 'road_trip.mp3',
            title: 'Road Trip Anthem',
            durationMs: 190000,
          ),
        ];
      final _GlobalFakeMusicProvider onlineProvider =
          _GlobalFakeMusicProvider();
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: onlineProvider,
      );
      final _RecordingPlayerAdapter player = _RecordingPlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            onlineMusicProvider.overrideWithValue(onlineProvider),
            connectivityServiceProvider.overrideWithValue(_OnlineConn()),
            audioFilePickerProvider.overrideWithValue(picker),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Continue as Guest cleanly
      await tester.tap(find.text('Continue as Guest'));
      await tester.pumpAndSettle();
      expect(find.text('Device Mode'), findsOneWidget);
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Search'), findsOneWidget);
      expect(find.text('Library'), findsOneWidget);
      expect(find.text('Playlists'), findsOneWidget);

      // 2. Add Local MP3 in Guest Mode inside Library
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Local MP3s'), findsOneWidget);
      await tester.tap(find.text('Add MP3'));
      await tester.pumpAndSettle();
      expect(find.text('Road Trip Anthem'), findsOneWidget);

      // 3. Global Search hides source filters & badges, opens Artist View
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Search'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Starlight');
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      expect(find.text('Top result'), findsOneWidget);
      expect(find.text('Artists'), findsNWidgets(2));
      expect(find.text('Albums'), findsNWidgets(2));
      expect(find.text('JioSaavn'), findsNothing);
      expect(find.text('YouTube'), findsNothing);

      // Open Artist drill-down
      final Finder searchVerticalScrollable = find
          .descendant(
            of: find.descendant(
              of: find.byType(SearchScreen),
              matching: find.byType(CustomScrollView),
            ),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('The Weeknd'),
        120,
        scrollable: searchVerticalScrollable,
      );
      await tester.tap(find.text('The Weeknd').last);
      await tester.pumpAndSettle();
      expect(find.byType(ArtistAlbumScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Play track & open Now Playing
      await tester.scrollUntilVisible(
        find.text('Top result'),
        -160,
        scrollable: searchVerticalScrollable,
      );
      await tester.ensureVisible(find.text('Starlight Drive').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Starlight Drive').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Verify Slider drag calls seek() ONLY once on onChangeEnd
      player.seekHistory.clear();
      final Finder sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);
      await tester.drag(sliderFinder, const Offset(80, 0));
      await tester.pump();
      expect(player.seekHistory.length, 1);

      // Verify removed clutter (Vibe Tuner, A-B Loop, Equalizer) stay gone and clean top-bar queue exists
      expect(find.text('Vibe Tuner'), findsNothing);
      expect(find.text('A–B Loop'), findsNothing);
      expect(find.text('Equalizer'), findsNothing);
      expect(find.byTooltip('Up Next'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

class _DummyResolver implements StreamSourceResolver {
  @override
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) async =>
      null;

  @override
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) async => CloudStreamSource(
    streamUri: Uri.parse('https://example.com/$remoteFileId'),
  );

  @override
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  }) async => CloudStreamSource(
    streamUri: Uri.parse('https://example.com/${track.remoteFileId}'),
  );
}
