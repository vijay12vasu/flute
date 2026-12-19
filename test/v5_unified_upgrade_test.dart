import 'dart:async';
import 'dart:convert';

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
import 'package:flute/core/network/network_speed_tracker.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/core/widgets/aurora_glass.dart';
import 'package:flute/core/theme/flute_icons.dart';
import 'package:flute/features/home/presentation/home_screen.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/library/presentation/library_screen.dart';
import 'package:flute/features/player/presentation/lyrics_panel.dart';
import 'package:flute/features/player/presentation/now_playing_screen.dart';
import 'package:flute/features/player/presentation/up_next_queue_sheet.dart';
import 'package:flute/features/playlists/presentation/playlist_detail_screen.dart';
import 'package:flute/features/playlists/presentation/playlist_providers.dart';
import 'package:flute/features/playlists/presentation/playlists_screen.dart';
import 'package:flute/features/search/presentation/search_providers.dart';
import 'package:flute/features/search/presentation/search_screen.dart';
import 'package:flute/features/settings/presentation/settings_screen.dart';
import 'package:flute/online_music/jiosaavn/jiosaavn_music_provider.dart';
import 'package:flute/online_music/newpipe/newpipe_music_provider.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _MemSecureStorage implements SecureStorageService {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<void> clearAll() async => _data.clear();

  @override
  Future<void> delete({required String key}) async => _data.remove(key);

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> write({required String key, required String value}) async {
    _data[key] = value;
  }
}

class _StubCloudProvider implements CloudStorageProvider {
  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<CloudAccountProfile> signIn() async => const CloudAccountProfile(
    providerType: CloudProviderType.googleDrive,
    accountId: 'acc-v5',
    email: 'v5@gmail.com',
    displayName: 'V5 User',
    rootFolderId: 'root-v5',
  );

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => signIn();

  @override
  Future<void> signOut() async {}

  @override
  Future<String> ensureRootFolder() async => 'root-v5';

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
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
        streamUri: Uri.parse('https://drive.example/$remoteFileId'),
        headers: const <String, String>{},
      );

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {}

  @override
  Future<String?> loadMetadataFile({required String fileName}) async => null;

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 1024, limitBytes: 1048576);
}

class _OnlineConnectivity implements ConnectivityService {
  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();

  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}
}

class _EmptyFilePicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
}

class _FakePlayerAdapter implements AudioPlayerAdapter {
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

  final List<Uri> loadCalls = <Uri>[];
  final List<Duration?> loadPositions = <Duration?>[];
  final List<Duration> seekCalls = <Duration>[];
  int playCount = 0;
  int pauseCount = 0;

  bool _isPlaying = false;
  FluteProcessingState _state = FluteProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 3, seconds: 30);

  void emitPosition(Duration position) {
    _position = position;
    _pos.add(position);
  }

  void emitProcessingState(FluteProcessingState state) {
    _state = state;
    _proc.add(state);
  }

  @override
  bool get playing => _isPlaying;

  @override
  FluteProcessingState get processingState => _state;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => const Duration(seconds: 30);

  @override
  double get speed => 1.0;

  @override
  Duration? get duration => _duration;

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
    loadCalls.add(uri);
    loadPositions.add(initialPosition);
    _position = initialPosition ?? Duration.zero;
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _duration = const Duration(minutes: 3, seconds: 30);
    _dur.add(_duration);
    return _duration;
  }

  @override
  Future<void> play() async {
    playCount += 1;
    _isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCount += 1;
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _playing.add(false);
    _state = FluteProcessingState.idle;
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

class _StubStreamResolver implements StreamSourceResolver {
  int resolveCount = 0;

  @override
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) async {
    resolveCount += 1;
    return CloudStreamSource(
      streamUri: Uri.parse(
        'https://cdn.example/song_${remoteFileId}_$resolveCount.mp4',
      ),
      headers: const <String, String>{},
      contentType: 'audio/mp4',
    );
  }

  @override
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  }) async {
    resolveCount += 1;
    return CloudStreamSource(
      streamUri: Uri.parse(
        'https://cdn.example/song_${track.trackId}_$resolveCount.mp4',
      ),
      headers: const <String, String>{},
      contentType: 'audio/mp4',
    );
  }

  @override
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) async =>
      null;
}

class _V5FakeOnlineProvider
    implements ProgressiveOnlineMusicProvider, DiscoverableOnlineMusicProvider {
  @override
  String get providerId => 'fake_v5';

  @override
  void clearCache() {}

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>['Blinding Lights', 'Blinding Sun'];

  @override
  Future<OnlineSuggestionBundle> fetchSuggestionBundle(String query) async =>
      const OnlineSuggestionBundle(
        suggestions: <String>['Blinding Lights', 'Blinding Sun'],
      );

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async =>
      const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'trend_1',
          title: 'Starboy',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 230000,
          encryptedMediaUrl: 'enc-starboy',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'trend_2',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          album: 'After Hours',
          durationMs: 200000,
          encryptedMediaUrl: 'enc-blinding',
        ),
      ];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async =>
      throw UnimplementedError();

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://cdn.example/$encryptedMediaUrl.mp4')];

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://cdn.example/$encryptedMediaUrl.mp4');

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://cdn.example/$streamToken.mp4'),
    contentType: 'audio/mp4',
  );

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async => OnlineSearchPage(
    items: await fetchTrendingTracks(),
    page: 1,
    hasMore: false,
    total: 2,
  );

  @override
  Stream<OnlineSearchPage> searchSongsProgressive(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async* {
    yield await searchSongs(query, page: page, limit: limit);
  }
}

class _StubNewPipeYouTubeProvider extends YouTubeOnlineMusicProvider {
  _StubNewPipeYouTubeProvider()
    : super(qualityProvider: () => AudioQualityMode.balanced);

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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('NewPipeMusicProvider searches services, rejects <30s clips, extracts audio streams with 45m RAM cache, and races parallel bridge', () async {
    const MethodChannel channel = MethodChannel('com.flute.app/newpipe_test');
    int extractCalls = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          if (call.method == 'search') {
            final Map<dynamic, dynamic> args =
                call.arguments as Map<dynamic, dynamic>;
            if (args['service'] == 'ytmusic_songs') {
              return <Map<String, Object?>>[
                <String, Object?>{
                  'url': 'https://music.youtube.com/watch?v=short30',
                  'title': 'Short Clip',
                  'artist': 'Demo',
                  'durationMs': 18000,
                },
                <String, Object?>{
                  'url': 'https://music.youtube.com/watch?v=valid_np_1',
                  'title': 'Midnight City',
                  'artist': 'M83',
                  'durationMs': 243000,
                  'artworkUrl': 'https://img.example/m83.jpg',
                },
              ];
            }
            return <Map<String, Object?>>[];
          }
          if (call.method == 'extractAudioStream') {
            extractCalls += 1;
            final Map<dynamic, dynamic> args =
                call.arguments as Map<dynamic, dynamic>;
            final String target = args['url'] as String;
            if (target.contains('short_extract')) {
              return <String, Object?>{
                'url': 'https://audio.example/clip.m4a',
                'durationMs': 12000,
                'mimeType': 'audio/mp4',
              };
            }
            return <String, Object?>{
              'url': 'https://audio.example/fast_m83.m4a',
              'durationMs': 243000,
              'mimeType': 'audio/mp4',
            };
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    DateTime clock = DateTime.utc(2026, 12, 10, 12, 0);
    final NewPipeMusicProvider np = NewPipeMusicProvider(
      channel: channel,
      streamCacheTtl: const Duration(minutes: 45),
      nowProvider: () => clock,
    );

    // Search filters out < 30s clips cleanly
    final OnlineSearchPage searchPage = await np.searchSongs('Midnight City');
    expect(searchPage.items.length, 1);
    expect(searchPage.items.single.title, 'Midnight City');
    expect(searchPage.items.single.providerId, OnlineSourceProviders.newpipe);

    // Extract rejects < 30s stream duration
    await expectLater(
      () => np.resolvePlayableStream(
        'https://music.youtube.com/watch?v=short_extract',
        AudioQualityMode.balanced,
      ),
      throwsA(isA<OnlineMusicException>()),
    );

    // Extract caches in RAM for 45 minutes
    final ResolvedAudioStream s1 = await np.resolvePlayableStream(
      'https://music.youtube.com/watch?v=valid_np_1',
      AudioQualityMode.balanced,
    );
    expect(s1.streamUri.toString(), 'https://audio.example/fast_m83.m4a');
    expect(extractCalls, 2); // 1 short + 1 valid

    clock = clock.add(const Duration(minutes: 30));
    final ResolvedAudioStream s2 = await np.resolvePlayableStream(
      'https://music.youtube.com/watch?v=valid_np_1',
      AudioQualityMode.balanced,
    );
    expect(s2.streamUri, s1.streamUri);
    expect(extractCalls, 2); // cache hit!

    clock = clock.add(const Duration(minutes: 20)); // past 45m TTL
    await np.resolvePlayableStream(
      'https://music.youtube.com/watch?v=valid_np_1',
      AudioQualityMode.balanced,
    );
    expect(extractCalls, 3);

    // Parallel Audio Resolution Race inside AggregatedOnlineMusicProvider picks fastest valid stream
    final MockClient jioDelayedClient = MockClient((http.Request req) async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return http.Response('{"results":[]}', 200);
    });
    final JioSaavnMusicProvider slowJio = JioSaavnMusicProvider(
      httpClientFactory: () => jioDelayedClient,
    );
    final AggregatedOnlineMusicProvider agg = AggregatedOnlineMusicProvider(
      jioSaavnProvider: slowJio,
      youTubeProvider: _StubNewPipeYouTubeProvider(),
      newPipeProvider: np,
    );
    addTearDown(agg.close);

    final ResolvedAudioStream raced = await agg.resolvePlayableStream(
      'deezer::Midnight City::M83::243000',
      AudioQualityMode.balanced,
      sourceProvider: OnlineSourceProviders.deezer,
    );
    expect(raced.streamUri.toString(), 'https://audio.example/fast_m83.m4a');
  });

  test('FluteAudioHandler 5-second Stall Watchdog recovers playback and Bluetooth auto-resume obeys preference', () async {
    final _FakePlayerAdapter player = _FakePlayerAdapter();
    final _StubStreamResolver resolver = _StubStreamResolver();
    final FluteAudioHandler handler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: player,
      queueManager: QueueManager(),
    );
    addTearDown(() async {
      await handler.dispose();
      await player.dispose();
    });

    const PlayableTrack track = PlayableTrack(
      trackId: 11,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'drive-11',
      title: 'Night Runner',
      durationMs: 200000,
    );
    await handler.playTracks(<PlayableTrack>[track]);
    final int initialResolves = resolver.resolveCount;

    // Simulate active playing but stuck buffering for > 3.5 seconds at same position
    NetworkSpeedTracker.instance.reset();
    addTearDown(NetworkSpeedTracker.instance.reset);
    player.emitPosition(const Duration(seconds: 42));
    player.emitProcessingState(FluteProcessingState.buffering);
    await Future<void>.delayed(const Duration(milliseconds: 3750));

    // 3.5s Stall Watchdog marks slow network (48 kbps fallback), refreshes source & resumes
    expect(NetworkSpeedTracker.instance.isSlowNetwork, isTrue);
    expect(resolver.resolveCount, greaterThan(initialResolves));
    expect(player.loadPositions, contains(const Duration(seconds: 42)));

    // Verify Bluetooth disconnect / connect auto-resume listener inside real audioHandlerProvider
    final _FakePlayerAdapter btPlayer = _FakePlayerAdapter();
    addTearDown(btPlayer.dispose);
    final StreamController<String> deviceCtrl =
        StreamController<String>.broadcast();
    addTearDown(deviceCtrl.close);
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: CloudProviderRegistry(<CloudStorageProvider>[
        _StubCloudProvider(),
      ]),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        libraryRepositoryProvider.overrideWithValue(libRepo),
        secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
        streamSourceResolverProvider.overrideWithValue(resolver),
        audioPlayerAdapterOverrideProvider.overrideWithValue(btPlayer),
        audioDeviceEventsOverrideProvider.overrideWithValue(deviceCtrl.stream),
      ],
    );
    addTearDown(container.dispose);

    final PlaybackController ctrl = container.read(
      playbackControllerProvider.notifier,
    );
    await ctrl.playTracks(<PlayableTrack>[track]);
    expect(btPlayer.playing, isTrue);

    deviceCtrl.add('disconnected:bluetooth');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(btPlayer.playing, isFalse);

    // Disabled by default: reconnect stays paused
    deviceCtrl.add('connected:bluetooth');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(btPlayer.playing, isFalse);

    // Enabled preference: reconnect auto-resumes paused session cleanly
    await container
        .read(playbackPreferencesProvider.notifier)
        .setBluetoothAutoResumeEnabled(true);
    deviceCtrl.add('connected:bluetooth');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(btPlayer.playing, isTrue);
  });

  test('5-layer lyrics parses YouTube timedtext json3 + lyrics.ovh fallback + translated Drift JSON cache', () async {
    final String json3Payload = jsonEncode(<String, Object?>{
      'events': <Map<String, Object?>>[
        <String, Object?>{
          'tStartMs': 2500,
          'segs': <Map<String, Object?>>[
            <String, Object?>{'utf8': 'Hello from YouTube '},
            <String, Object?>{'utf8': 'captions'},
          ],
        },
        <String, Object?>{
          'tStartMs': 6000,
          'segs': <Map<String, Object?>>[
            <String, Object?>{'utf8': '\n'},
          ],
        },
        <String, Object?>{
          'tStartMs': 9100,
          'segs': <Map<String, Object?>>[
            <String, Object?>{'utf8': 'Second lyric line'},
          ],
        },
      ],
    });
    final List<SyncedLyricLine> ytParsed =
        LrclibLyricsService.parseYouTubeTimedTextJson3(json3Payload);
    expect(ytParsed.length, 2);
    expect(ytParsed[0].timestamp, const Duration(milliseconds: 2500));
    expect(ytParsed[0].text, 'Hello from YouTube captions');
    expect(ytParsed[1].text, 'Second lyric line');

    // lyrics.ovh fallback when LRCLIB & YTMusic/YouTube have nothing
    final MockClient lyricsClient = MockClient((http.Request req) async {
      if (req.url.host.contains('lyrics.ovh')) {
        return http.Response(
          jsonEncode(<String, Object?>{
            'lyrics': 'Line one from lyrics.ovh\nLine two from lyrics.ovh',
          }),
          200,
        );
      }
      return http.Response('[]', 404);
    });
    final LrclibLyricsService service = LrclibLyricsService(
      httpClientFactory: () => lyricsClient,
    );
    final TrackLyricsResult ovhRes = await service.fetchLyrics(
      title: 'Obscure Indie Song',
      artist: 'Indie Band',
    );
    expect(ovhRes.plainLyrics, contains('Line one from lyrics.ovh'));

    // Drift translatedLyricsCacheJson roundtrip
    final String encodedCache = LrclibLyricsService.encodeTranslatedCache(
      targetLang: 'es',
      lines: const <String>['Hola mundo', 'Segunda linea'],
    );
    expect(
      LrclibLyricsService.decodeTranslatedCache(encodedCache, targetLang: 'es'),
      const <String>['Hola mundo', 'Segunda linea'],
    );
    expect(
      LrclibLyricsService.decodeTranslatedCache(encodedCache, targetLang: 'fr'),
      isNull,
    );
  });

  testWidgets(
    'Playlist Settings (Sort Most Played + On-Demand Reorder), Smart Resume, Add-to-Playlist Keyboard Lockout + 1-Tap Undo, & 360x640 Redesigned Screens',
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

      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[_StubCloudProvider()],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final int t1 = await db
          .into(db.tracks)
          .insert(
            TracksCompanion(
              cloudAccountId: Value<int>(account.id),
              cloudType: const Value<CloudProviderType>(
                CloudProviderType.googleDrive,
              ),
              remoteFileId: const Value<String>('track-low-plays'),
              title: const Value<String>('Alpha Track'),
              artist: const Value<String?>('Artist A'),
              durationMs: const Value<int?>(180000),
              playCount: const Value<int>(1),
              inLibrary: const Value<bool>(true),
            ),
          );
      final int t2 = await db
          .into(db.tracks)
          .insert(
            TracksCompanion(
              cloudAccountId: Value<int>(account.id),
              cloudType: const Value<CloudProviderType>(
                CloudProviderType.googleDrive,
              ),
              remoteFileId: const Value<String>('track-high-plays'),
              title: const Value<String>('Beta Track'),
              artist: const Value<String?>('Artist B'),
              durationMs: const Value<int?>(200000),
              playCount: const Value<int>(25),
              inLibrary: const Value<bool>(true),
            ),
          );

      final Playlist p = await playlistRepo.createPlaylist(name: 'Gym Mix');
      await playlistRepo.addTrackToPlaylist(playlistId: p.id, trackId: t1);
      await playlistRepo.addTrackToPlaylist(playlistId: p.id, trackId: t2);
      await playlistRepo.savePlaylistResumeState(
        playlistId: p.id,
        trackRemoteFileId: 'track-low-plays',
        positionMs: 42000,
      );

      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: _StubStreamResolver(),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(() async {
        await handler.dispose();
        await player.dispose();
      });

      final _V5FakeOnlineProvider fakeOnline = _V5FakeOnlineProvider();

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-playlist-detail'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PlaylistDetailScreen(playlistId: p.id, account: account),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Smart Resume badge appears & drag handles are hidden by default
      expect(find.text('Resume'), findsWidgets);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);

      // Open Playlist Settings -> Toggle Sort by Most Played ON
      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Sort by Most Played'), findsOneWidget);
      await tester.tap(find.text('Sort by Most Played'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Verify Beta Track (25 plays) sorts above Alpha Track (1 play)
      final double betaY = tester.getTopLeft(find.text('Beta Track')).dy;
      final double alphaY = tester.getTopLeft(find.text('Alpha Track')).dy;
      expect(betaY, lessThan(alphaY));
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

      // Play-count updates refresh row metadata without changing the visible
      // order until the detail screen is opened again.
      for (int i = 0; i < 35; i++) {
        await libRepo.recordTrackPlayed(t1);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.getTopLeft(find.text('Beta Track')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha Track')).dy),
      );

      // A fresh detail screen captures the updated sort order on entry.
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-playlist-detail-reopened'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PlaylistDetailScreen(playlistId: p.id, account: account),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.getTopLeft(find.text('Alpha Track')).dy,
        lessThan(tester.getTopLeft(find.text('Beta Track')).dy),
      );
      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // Enable Reorder Songs -> closes settings & shows drag handles until Done
      await tester.tap(find.text('Reorder Songs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byIcon(FluteIcons.drag), findsWidgets);
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byIcon(FluteIcons.drag), findsNothing);

      // Render redesigned HomeScreen on 360x640 with zero overflow
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-home'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: HomeScreen(
                account: account,
                onOpenSearch: () {},
                onOpenLibrary: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Quick picks'), findsOneWidget);
      final Rect greetingRect = tester.getRect(find.textContaining('Good '));
      final Rect quickPicksGridRect = tester.getRect(
        find
            .descendant(
              of: find.byType(SliverGrid).first,
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      expect(greetingRect.bottom, lessThan(quickPicksGridRect.top));
      await tester.scrollUntilVisible(
        find.text('Jump back in'),
        160,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pump();
      expect(find.text('Jump back in'), findsOneWidget);

      // Library Vault renders 'Your Vault' + tabular track count badge without overflow
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-library'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(body: LibraryScreen(account: account)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Your Vault'), findsOneWidget);

      // SearchScreen renders numbered Trending Now list on 360x640
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-search'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyFilePicker()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Trending now'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Starboy'), findsOneWidget);

      // Verify 1-tap Add-to-Playlist sheet keeps keyboard locked out
      await playlistRepo.createPlaylist(name: 'Workout Mix');
      final List<Track> fetchedTracks = (await tester.runAsync(
        () => libRepo.watchTracksForAccount(account.id).first,
      ))!;
      final FocusNode lockedFocus = FocusNode();
      addTearDown(lockedFocus.dispose);
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-picker'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (BuildContext ctx, WidgetRef ref, _) {
                return Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => showAddToPlaylistSheet(
                        ctx,
                        ref,
                        tracks: <Track>[fetchedTracks.first],
                        cloudType: account.cloudType,
                        focusNodeToLock: lockedFocus,
                      ),
                      child: const Text('Open Picker'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Picker'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(lockedFocus.canRequestFocus, isFalse);
      expect(find.text('Liked Songs'), findsOneWidget);
      expect(find.text('Gym Mix'), findsOneWidget);

      // 1-tap Workout Mix saves & shows Undo floating pill, then restores focus lock cleanly
      await tester.tap(find.text('Workout Mix'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Undo'), findsOneWidget);
      expect(lockedFocus.canRequestFocus, isTrue);

      // SettingsScreen keeps playback controls and removes the Wrapped surface.
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-settings'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(home: SettingsScreen(account: account)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Bluetooth Auto-Resume on Connect'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Bluetooth Auto-Resume on Connect'), findsOneWidget);
      expect(find.textContaining('Wrapped'), findsNothing);

      // UpNextQueueSheet renders 'N songs • M min left' + 'Previously Played'
      await tester.runAsync(() async {
        await handler.playTracks(<PlayableTrack>[
          PlayableTrack.fromTrack(fetchedTracks[0]),
          PlayableTrack.fromTrack(fetchedTracks[1]),
        ]);
        await handler.skipToNext();
      });
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-queue'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: const MaterialApp(home: Scaffold(body: UpNextQueueSheet())),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('min left'), findsOneWidget);
      expect(find.textContaining('Previously Played'), findsOneWidget);

      // NowPlayingScreen renders clean layout + -MM:SS remaining toggle
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-now-playing'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(fakeOnline),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: const MaterialApp(home: NowPlayingScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('3:30'), findsOneWidget);
      await tester.tap(find.text('3:30'));
      await tester.pump();
      expect(find.text('-3:30'), findsOneWidget);

      // FullScreenCinematicLyricsView empty state shows Edit Title to Retry
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-lyrics'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            lrclibLyricsServiceProvider.overrideWithValue(
              LrclibLyricsService(
                httpClientFactory: () => MockClient(
                  (http.Request _) async => http.Response('[]', 404),
                ),
              ),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: FullScreenCinematicLyricsView(
              initialTrack: PlayableTrack.fromTrack(fetchedTracks.first),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Edit Title to Retry'), findsOneWidget);
    },
  );

  test('NetworkSpeedTracker low-internet adaptation, 1-to-1 line translation mapping, and Top-6 Search prewarm', () async {
    NetworkSpeedTracker.instance.reset();
    addTearDown(NetworkSpeedTracker.instance.reset);

    expect(NetworkSpeedTracker.instance.isSlowNetwork, isFalse);
    NetworkSpeedTracker.instance.recordLatency(
      const Duration(milliseconds: 950),
    );
    expect(NetworkSpeedTracker.instance.isSlowNetwork, isTrue);
    NetworkSpeedTracker.instance.recordLatency(
      const Duration(milliseconds: 220),
    );
    expect(NetworkSpeedTracker.instance.isSlowNetwork, isTrue);
    NetworkSpeedTracker.instance.recordLatency(
      const Duration(milliseconds: 180),
    );
    expect(NetworkSpeedTracker.instance.isSlowNetwork, isFalse);

    // 1-to-1 batched `[[idx]]` line translation mapping across > 12 lines
    final List<String> manyLines = List<String>.generate(
      15,
      (int i) => 'Original line $i',
    );
    final MockClient translateClient = MockClient((http.Request req) async {
      final String q = req.url.queryParameters['q'] ?? '';
      final List<String> linesInBatch = q.split('\n');
      final String translatedOut = linesInBatch
          .map((String raw) {
            final RegExpMatch? m = RegExp(r'^\[\[(\d+)\]\]\s*(.*)$')
                .firstMatch(raw);
            if (m == null) {
              return raw;
            }
            return '[[${m.group(1)}]] Traducida ${m.group(1)}';
          })
          .join('\n');
      return http.Response(
        jsonEncode(<Object?>[
          <Object?>[
            <Object?>[translatedOut, q],
          ],
        ]),
        200,
      );
    });
    final LrclibLyricsService svc = LrclibLyricsService(
      httpClientFactory: () => translateClient,
    );
    final List<String> aligned = await svc.translateOrRomanizeLines(
      manyLines,
      targetLang: 'es',
    );
    expect(aligned.length, 15);
    expect(aligned[0], 'Traducida 0');
    expect(aligned[14], 'Traducida 14');

    // Search pre-warms Top 6 online tracks in RAM when cellular / slow-network switches to 48 kbps
    NetworkSpeedTracker.instance.markSlow();
    final List<AudioQualityMode> resolvedQualities = <AudioQualityMode>[];
    final List<String> resolvedIds = <String>[];
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final CloudProviderRegistry reg = CloudProviderRegistry(
      <CloudStorageProvider>[_StubCloudProvider()],
    );
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: reg,
      onlineMusic: _QualityTrackingOnlineProvider(
        onResolve: (String token, AudioQualityMode q) {
          resolvedIds.add(token);
          resolvedQualities.add(q);
        },
      ),
      qualityProvider: () => NetworkSpeedTracker.instance.isSlowNetwork
          ? AudioQualityMode.lowData
          : AudioQualityMode.high,
    );
    await libRepo.connectAccount(CloudProviderType.googleDrive);

    final FluteAudioHandler prewarmHandler = FluteAudioHandler(
      streamResolver: LibraryStreamSourceResolver(libRepo),
      playerAdapter: _FakePlayerAdapter(),
      queueManager: QueueManager(),
    );
    addTearDown(prewarmHandler.dispose);

    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        cloudProviderRegistryProvider.overrideWithValue(reg),
        libraryRepositoryProvider.overrideWithValue(libRepo),
        secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
        onlineMusicProvider.overrideWithValue(_EightHitsOnlineProvider()),
        audioHandlerProvider.overrideWithValue(prewarmHandler),
      ],
    );
    addTearDown(container.dispose);

    await container
        .read(onlineSearchControllerProvider.notifier)
        .submitNow('starboy');
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(resolvedIds.length, 4);
    expect(resolvedQualities, everyElement(AudioQualityMode.lowData));
  });

  testWidgets(
    'Full-Screen Distraction-Free Lyrics hides -0.5s/+0.5s & Slider while rendering real-on-top + dimmed translation, and FlutePageBackdrop + PlaylistsScreen render on 360x640',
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
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[_StubCloudProvider()],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: _StubStreamResolver(),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(() async {
        await handler.dispose();
        await player.dispose();
      });

      final MockClient lyricsAndTranslateClient = MockClient((
        http.Request req,
      ) async {
        if (req.url.host.contains('lrclib.net')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Moonlight',
              'artistName': 'Solo Artist',
              'syncedLyrics': '[00:02.00] Hello world\n[00:10.00] Second line',
            }),
            200,
          );
        }
        if (req.url.host.contains('translate.googleapis.com')) {
          return http.Response(
            jsonEncode(<Object?>[
              <Object?>[
                <Object?>['[[0]] Hola mundo\n[[1]] Segunda linea', 'input'],
              ],
            ]),
            200,
          );
        }
        return http.Response('[]', 404);
      });

      const PlayableTrack playing = PlayableTrack(
        trackId: 91,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-91',
        title: 'Moonlight',
        artist: 'Solo Artist',
        durationMs: 210000,
      );

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-distraction-free-lyrics'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            lrclibLyricsServiceProvider.overrideWithValue(
              LrclibLyricsService(
                httpClientFactory: () => lyricsAndTranslateClient,
              ),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: const MaterialApp(
            home: FullScreenCinematicLyricsView(initialTrack: playing),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Verify clutter is completely absent
      expect(find.text('-0.5s'), findsNothing);
      expect(find.text('+0.5s'), findsNothing);
      expect(find.byType(Slider), findsNothing);
      expect(find.byTooltip('Share 9:16 Lyric Card'), findsNothing);

      // Only Close, 文A, Play/Pause, and lyrics remain
      expect(find.byTooltip('Close Lyrics'), findsOneWidget);
      expect(find.text('文A'), findsOneWidget);
      expect(find.byTooltip('Play'), findsOneWidget);
      expect(find.text('Hello world'), findsOneWidget);

      // Tap 文A -> renders real lyrics on top + dimmed translation directly underneath
      await tester.tap(find.text('文A'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Hello world'), findsOneWidget);
      expect(find.text('Hola mundo'), findsOneWidget);
      expect(find.text('Second line'), findsOneWidget);
      expect(find.text('Segunda linea'), findsOneWidget);

      final double origY = tester.getTopLeft(find.text('Hello world')).dy;
      final double transY = tester.getTopLeft(find.text('Hola mundo')).dy;
      expect(origY, lessThan(transY));

      // Verify PlaylistsScreen & FlutePageBackdrop + Settings Auto (Network-Smart) render cleanly on 360x640
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-playlists-backdrop'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(_V5FakeOnlineProvider()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: FlutePageBackdrop(
                child: PlaylistsScreen(account: account),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(FlutePageBackdrop), findsOneWidget);
      expect(find.text('Playlists'), findsOneWidget);

      tester.view.physicalSize = const Size(900, 1400);
      await tester.pump();
      final PlaylistRepository deleteRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final Playlist firstDelete = await deleteRepo.createPlaylist(
        name: 'Delete From List',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final Finder firstCardRow = find
          .ancestor(of: find.text(firstDelete.name), matching: find.byType(Row))
          .first;
      await tester.ensureVisible(find.text(firstDelete.name).first);
      await tester.tap(
        find.descendant(
          of: firstCardRow,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      final Playlist detailDelete = await deleteRepo.createPlaylist(
        name: 'Delete From Detail',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final Finder detailTitle = find.text(detailDelete.name);
      await tester.ensureVisible(detailTitle);
      await tester.tap(detailTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Playlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Playlist'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      expect(await deleteRepo.getPlaylistDetail(detailDelete.id), isNull);

      // Favorites is a smart collection and does not expose playlist deletion.
      await tester.tap(find.text('Favorites').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Delete Playlist'), findsNothing);
      expect(await deleteRepo.getPlaylistDetail(detailDelete.id), isNull);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-settings-auto'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(home: SettingsScreen(account: account)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Auto (Network-Smart)'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Auto (Network-Smart)'), findsOneWidget);
    },
  );

  test('Studio Title Cleaner, Taste Radio Dedup, Lyric Phrase Search, and Smart English Auto-Detection', () async {
    expect(
      StrictQueryRelevanceFilter.cleanStudioTitle(
        'Kesariya (From "Brahmastra") [4K Lyrical] | Official Video',
      ),
      'Kesariya',
    );
    expect(
      StrictQueryRelevanceFilter.cleanStudioTitle(
        'Starlight (Slowed + Reverb) [Full Video Song]',
      ),
      'Starlight (Slowed + Reverb)',
    );

    const OnlineTrackResult seed = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'seed-1',
      title: 'Blinding Lights',
      artist: 'The Weeknd',
      album: 'After Hours',
      durationMs: 200000,
      encryptedMediaUrl: 'enc-seed-1',
    );
    final List<OnlineTrackResult> radioFiltered =
        StrictQueryRelevanceFilter.filterTasteRadioCandidates(
          seed,
          const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.youtube,
              remoteId: 'dup-1',
              title: 'Blinding Lights (Official Video)',
              artist: 'The Weeknd',
              encryptedMediaUrl: 'enc-dup-1',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'dup-2',
              title: 'Blinding Lights (Slowed + Reverb)',
              artist: 'Various',
              encryptedMediaUrl: 'enc-dup-2',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'keep-1',
              title: 'Save Your Tears (Official Audio)',
              artist: 'The Weeknd - Topic',
              album: 'After Hours',
              durationMs: 215000,
              encryptedMediaUrl: 'enc-keep-1',
            ),
          ],
        );
    expect(radioFiltered.length, 1);
    expect(radioFiltered.first.title, 'Save Your Tears');
    expect(radioFiltered.first.artist, 'The Weeknd');

    // English detection hides 文A for English songs and preserves it for Tamil/Hindi/Spanish
    expect(
      LrclibLyricsService.isProbablyEnglish(const <String>[
        'I been tryna call',
        'I have been on my own for long enough',
        'Maybe you can show me how to love',
      ]),
      isTrue,
    );
    expect(
      LrclibLyricsService.isProbablyEnglish(const <String>[
        'Naan un kadhal paattu paadava',
        'Tera mera dil hai yaad',
      ]),
      isFalse,
    );
    expect(
      LrclibLyricsService.isProbablyEnglish(const <String>['காதல் ஒரு பூ போல']),
      isFalse,
    );

    // Lyric snippet search resolves playable songs via LRCLIB + JioSaavn
    final LrclibLyricsService mockLrclib = LrclibLyricsService(
      httpClientFactory: () => MockClient((http.Request req) async {
        if (req.url.host.contains('lrclib.net')) {
          return http.Response(
            jsonEncode(<Map<String, Object?>>[
              <String, Object?>{
                'trackName': 'Save Your Tears',
                'artistName': 'The Weeknd',
                'syncedLyrics':
                    '[00:05.00] I saw you dancing in a crowded room',
              },
            ]),
            200,
          );
        }
        return http.Response('[]', 404);
      }),
    );
    final List<String> radioQueries = <String>[];
    final AggregatedOnlineMusicProvider agg = AggregatedOnlineMusicProvider(
      jioSaavnProvider: JioSaavnMusicProvider(
        httpClientFactory: () => MockClient((http.Request req) async {
          final String q = (req.url.queryParameters['q'] ?? '').toLowerCase();
          radioQueries.add(q);
          if (q.contains('save your tears')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'total': 1,
                'results': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'syt-1',
                    'song': 'Save Your Tears (Official Video)',
                    'primary_artists': 'The Weeknd',
                    'album': 'After Hours',
                    'duration': '215',
                    'encrypted_media_url': 'enc-syt',
                    'image': 'https://img.example/syt_150x150.jpg',
                  },
                ],
              }),
              200,
            );
          }
          if (q.contains('radio') ||
              q.contains('after hours') ||
              q.contains('weeknd')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'total': 2,
                'results': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'bl-dup',
                    'song': 'Blinding Lights',
                    'primary_artists': 'The Weeknd',
                    'duration': '200',
                    'encrypted_media_url': 'enc-bl',
                    'image': 'https://img.example/bl_150x150.jpg',
                  },
                  <String, Object?>{
                    'id': 'ih-1',
                    'song': 'In Your Eyes [4K Lyrical]',
                    'primary_artists': 'The Weeknd',
                    'duration': '237',
                    'encrypted_media_url': 'enc-ih',
                    'image': 'https://img.example/ih_150x150.jpg',
                  },
                  <String, Object?>{
                    'id': 'sz-1',
                    'song': 'Song for Zula',
                    'primary_artists': 'Phoebe Bridgers',
                    'duration': '240',
                    'encrypted_media_url': 'enc-sz',
                    'image': 'https://img.example/sz_150x150.jpg',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{'total': 0, 'results': <Object>[]}),
            200,
          );
        }),
      ),
      youTubeProvider: YouTubeOnlineMusicProvider(
        gateway: _EmptyYouTubeGateway(),
      ),
      lyricsService: mockLrclib,
    );
    addTearDown(agg.close);

    final OnlineSearchPage lyricPage = await agg.searchSongs(
      'dancing in a crowded room',
    );
    expect(lyricPage.items.map((e) => e.title), contains('Save Your Tears'));

    final List<OnlineTrackResult> builtRadio = await agg.buildTasteRadioQueue(
      seed,
      limit: 20,
      tasteArtists: const <String>['Phoebe Bridgers'],
      preferredLanguages: const <String>['English'],
    );
    expect(builtRadio.map((e) => e.title), <String>[
      'In Your Eyes',
      'Song for Zula',
    ]);
    expect(builtRadio.take(2).map((e) => e.artist).toSet(), hasLength(2));
    expect(
      radioQueries.any((String q) => q.contains('phoebe bridgers')),
      isTrue,
    );
  });

  testWidgets(
    '360x640 Upgrade: English Lyrics hides 文A + renders progress line, Playlist Shuffle toggles without play, Deduplicator cleans duplicates & Search seeds Taste Radio',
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
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[_StubCloudProvider()],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      // Seed duplicate entries of "Midnight City" inside a playlist
      final int tKeep = await db
          .into(db.tracks)
          .insert(
            TracksCompanion.insert(
              cloudAccountId: account.id,
              cloudType: CloudProviderType.googleDrive,
              remoteFileId: 'drive-mc-1',
              title: 'Midnight City',
              artist: const Value<String?>('M83'),
              playCount: const Value<int>(9),
              inLibrary: const Value<bool>(false),
            ),
          );
      final int tDup = await db
          .into(db.tracks)
          .insert(
            TracksCompanion.insert(
              cloudAccountId: account.id,
              cloudType: CloudProviderType.googleDrive,
              remoteFileId: 'drive-mc-2',
              title: 'Midnight City',
              artist: const Value<String?>('M83'),
              playCount: const Value<int>(1),
              inLibrary: const Value<bool>(false),
            ),
          );
      final Playlist pl = await playlistRepo.createPlaylist(
        name: 'Night Vibes',
      );
      await playlistRepo.addTrackToPlaylist(playlistId: pl.id, trackId: tKeep);
      await playlistRepo.addTrackToPlaylist(playlistId: pl.id, trackId: tDup);

      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: _StubStreamResolver(),
        playerAdapter: player,
        queueManager: QueueManager(),
      );
      addTearDown(() async {
        await handler.dispose();
        await player.dispose();
      });

      // 1. PlaylistDetailScreen: Shuffle pill toggles ONLY shuffle without starting playback,
      //    and Clean Duplicates & Heal Streams removes duplicate entry.
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-shuffle-dedup'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(_V5FakeOnlineProvider()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: PlaylistDetailScreen(playlistId: pl.id, account: account),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Shuffle'), findsOneWidget);
      expect(find.text('2 songs • 0:00'), findsOneWidget);

      await tester.tap(find.text('Shuffle'));
      await tester.pump();
      expect(handler.currentSnapshot.shuffleEnabled, isTrue);
      expect(find.text('Shuffled'), findsOneWidget);
      expect(player.loadCalls, isEmpty);
      expect(player.playCount, 0);

      await tester.tap(find.byTooltip('Playlist Settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Clean Duplicates & Heal Streams'));
      await tester.tap(find.text('Clean Duplicates & Heal Streams'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('1 song • 0:00'), findsOneWidget);

      // 2. FullScreenCinematicLyricsView with English lyrics hides 文A & shows bottom progress line
      final MockClient englishLyricsClient = MockClient((
        http.Request req,
      ) async {
        if (req.url.host.contains('lrclib.net')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Blinding Lights',
              'artistName': 'The Weeknd',
              'syncedLyrics': '[00:05.00] I been tryna call\n[00:12.00] I have been on my own for long enough\n[00:18.00] Maybe you can show me how to love',
            }),
            200,
          );
        }
        return http.Response('[]', 404);
      });
      const PlayableTrack englishPlaying = PlayableTrack(
        trackId: 101,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-en-1',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        durationMs: 200000,
      );
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-en-lyrics'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            lrclibLyricsServiceProvider.overrideWithValue(
              LrclibLyricsService(httpClientFactory: () => englishLyricsClient),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: const MaterialApp(
            home: FullScreenCinematicLyricsView(initialTrack: englishPlaying),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('I been tryna call'), findsOneWidget);
      expect(find.text('文A'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('lyrics-song-progress-line')),
        findsOneWidget,
      );

      // 3. SearchScreen seeds Taste-Based Radio queue (excluding duplicates) and UpNext renders Mood Steerer
      final _TasteRadioFakeProvider radioProvider = _TasteRadioFakeProvider();
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-search-radio'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(radioProvider),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  Expanded(
                    child: FlutePageBackdrop(
                      child: SearchScreen(account: account),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField).first, 'aurora');
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 120));

      await tester.tap(find.text('Aurora Dawn'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(handler.currentSnapshot.currentTrack?.title, 'Aurora Dawn');
      expect(
        handler.currentSnapshot.queue.map((e) => e.title).toList(),
        <String>['Aurora Dawn', 'Cosmic Silk', 'Velvet Horizon'],
      );

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('scope-upnext-steerer'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            onlineMusicProvider.overrideWithValue(radioProvider),
            audioHandlerProvider.overrideWithValue(handler),
            tasteRadioSeedProvider.overrideWith(
              () => _PresetTasteSeedController(
                seed: radioProvider.seedTrack,
                cloudType: account.cloudType,
              ),
            ),
          ],
          child: const MaterialApp(home: Scaffold(body: UpNextQueueSheet())),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Same Artist'), findsOneWidget);
      expect(find.text('More Like This'), findsOneWidget);
      expect(find.text('Chill Switch'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

class _PresetTasteSeedController extends TasteRadioSeedController {
  _PresetTasteSeedController({required this.seed, required this.cloudType});

  final OnlineTrackResult seed;
  final CloudProviderType cloudType;

  @override
  TasteRadioSeedState? build() =>
      (seed: seed, mood: TasteRadioMood.moreLikeThis, cloudType: cloudType);
}

class _EmptyYouTubeGateway implements YouTubeCatalogGateway {
  @override
  Future<YouTubeCatalogEntry> getVideo(String videoId) =>
      throw const OnlineMusicException('empty');

  @override
  Future<({List<YouTubeCatalogEntry> entries, String title})> getPlaylist(
    String playlistId,
  ) async => (title: '', entries: const <YouTubeCatalogEntry>[]);

  @override
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  }) async => (entries: const <YouTubeCatalogEntry>[], hasMore: false);
}

class _TasteRadioFakeProvider extends _V5FakeOnlineProvider {
  final OnlineTrackResult seedTrack = const OnlineTrackResult(
    providerId: OnlineSourceProviders.jiosaavn,
    remoteId: 'aurora-1',
    title: 'Aurora Dawn',
    artist: 'Nova Pulse',
    album: 'Skyline',
    durationMs: 210000,
    encryptedMediaUrl: 'tok-aurora',
  );

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    return OnlineSearchPage(
      items: <OnlineTrackResult>[
        seedTrack,
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'aurora-dup',
          title: 'Aurora Dawn (Official Video)',
          artist: 'Nova Pulse',
          durationMs: 212000,
          encryptedMediaUrl: 'tok-aurora-dup',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'cosmic-2',
          title: 'Cosmic Silk',
          artist: 'Nova Pulse',
          durationMs: 205000,
          encryptedMediaUrl: 'tok-cosmic',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'velvet-3',
          title: 'Velvet Horizon',
          artist: 'Solaris',
          durationMs: 198000,
          encryptedMediaUrl: 'tok-velvet',
        ),
      ],
      page: 1,
      hasMore: false,
      total: 4,
    );
  }
}

class _QualityTrackingOnlineProvider extends _V5FakeOnlineProvider {
  _QualityTrackingOnlineProvider({required this.onResolve});

  final void Function(String token, AudioQualityMode quality) onResolve;

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    onResolve(streamToken, quality);
    return ResolvedAudioStream(
      streamUri: Uri.parse('https://cdn.example/$streamToken.mp4'),
      contentType: 'audio/mp4',
    );
  }
}

class _EightHitsOnlineProvider extends _V5FakeOnlineProvider {
  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    return OnlineSearchPage(
      items: List<OnlineTrackResult>.generate(
        8,
        (int i) => OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'hit_$i',
          title: 'Starboy Hit $i',
          artist: 'The Weeknd',
          durationMs: 210000,
          encryptedMediaUrl: 'tok-$i',
        ),
      ),
      page: 1,
      hasMore: false,
      total: 8,
    );
  }
}
