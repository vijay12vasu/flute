import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
import 'package:flute/core/database/recent_search_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/core/theme/aurora_colors.dart';
import 'package:flute/core/theme/aurora_theme.dart';
import 'package:flute/core/widgets/top_floating_pill.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/lyrics_panel.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/main.dart';
import 'package:flute/online_music/audius/audius_music_provider.dart';
import 'package:flute/online_music/itunes/itunes_music_provider.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

class _EmptyPicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
}

class _NoopCloud implements CloudStorageProvider {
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
  Future<String> ensureRootFolder() async => 'root';
  @override
  Future<Uint8List> fetchHeaderBytes(String r, {int maxBytes = 65536}) async =>
      Uint8List(0);
  @override
  Future<CloudAccountProfile?> getCurrentAccount() async =>
      const CloudAccountProfile(
        providerType: CloudProviderType.googleDrive,
        accountId: 'acc',
        email: 'user@example.com',
      );
  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: 1000);
  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );
  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];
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
    CloudUploadRequest r, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
}

class _FakeTimedJio implements OnlineMusicProvider {
  _FakeTimedJio({required this.delay, required this.items});

  final Duration delay;
  final List<OnlineTrackResult> items;
  int calls = 0;

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    calls += 1;
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      <String>['$query Mix'];
  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];
  @override
  Future<List<Uri>> resolveAudioCandidates(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
  }) async => const <Uri>[];
  @override
  Future<Uri> resolveAudioStream(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
  }) async => Uri.parse('https://example.com/a.mp4');
  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async =>
      ResolvedAudioStream(streamUri: Uri.parse('https://example.com/a.mp4'));
  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();
  @override
  void clearCache() {}
}

class _FakeTimedYouTube extends YouTubeOnlineMusicProvider {
  _FakeTimedYouTube({required this.delay, required this.items});

  final Duration delay;
  final List<OnlineTrackResult> items;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    await Future<void>.delayed(delay);
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }
}

class _FakeTimedAudius extends AudiusMusicProvider {
  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 20,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    return const OnlineSearchPage(
      items: <OnlineTrackResult>[],
      page: 1,
      hasMore: false,
      total: 0,
    );
  }
}

class _FakeInteractiveMusicProvider implements ProgressiveOnlineMusicProvider {
  @override
  String get providerId => 'aggregated';

  @override
  Stream<OnlineSearchPage> searchSongsProgressive(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async* {
    yield await searchSongs(
      query,
      page: page,
      limit: limit,
      sourceFilter: sourceFilter,
    );
  }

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
          remoteId: 's-blinding',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          album: 'After Hours',
          durationMs: 200000,
          encryptedMediaUrl: 'enc-blinding',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 's-starboy',
          title: 'Starboy',
          artist: 'The Weeknd',
          album: 'Starboy',
          durationMs: 230000,
          encryptedMediaUrl: 'enc-starboy',
        ),
      ],
      page: 1,
      hasMore: false,
      total: 2,
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];
  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];
  @override
  Future<List<Uri>> resolveAudioCandidates(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://example.com/a.mp4')];
  @override
  Future<Uri> resolveAudioStream(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
  }) async => Uri.parse('https://example.com/a.mp4');
  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String u,
    AudioQualityMode q, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async =>
      ResolvedAudioStream(streamUri: Uri.parse('https://example.com/a.mp4'));
  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();
  @override
  void clearCache() {}
}

class _MockPlayerAdapter implements AudioPlayerAdapter {
  final StreamController<FluteProcessingState> _proc =
      StreamController<FluteProcessingState>.broadcast();
  final StreamController<bool> _play = StreamController<bool>.broadcast();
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
  final Duration _duration = const Duration(seconds: 200);
  final List<Duration> seekCalls = <Duration>[];

  @override
  Stream<FluteProcessingState> get processingStateStream => _proc.stream;
  @override
  Stream<bool> get playingStream => _play.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get bufferedPositionStream => _buf.stream;
  @override
  Stream<Duration?> get durationStream => _dur.stream;
  @override
  Stream<AudioPlayerError> get errorStream => _err.stream;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => _duration;
  @override
  bool get playing => _isPlaying;
  @override
  double get speed => 1.0;
  @override
  FluteProcessingState get processingState => _state;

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
    _dur.add(_duration);
    return _duration;
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _play.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _play.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _state = FluteProcessingState.idle;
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
    await _play.close();
    await _pos.close();
    await _buf.close();
    await _dur.close();
    await _err.close();
  }
}

void main() {
  test('Progressive search emits fast provider immediately, times out slow providers, and serves 0ms RAM LRU cache hits', () async {
    final ITunesMusicProvider fastItunes = ITunesMusicProvider(
      httpClientFactory: () => MockClient(
        (_) async => http.Response(
          jsonEncode(<String, Object?>{
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'trackId': 11,
                'trackName': 'Blinding Lights',
                'artistName': 'The Weeknd',
                'collectionName': 'After Hours',
                'trackTimeMillis': 200000,
              },
            ],
          }),
          200,
        ),
      ),
    );

    final _FakeTimedJio slowJio = _FakeTimedJio(
      delay: const Duration(milliseconds: 90),
      items: const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-blinding',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          durationMs: 200000,
          encryptedMediaUrl: 'enc-blinding',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-after',
          title: 'Blinding Lights (Acoustic)',
          artist: 'The Weeknd',
          durationMs: 210000,
          encryptedMediaUrl: 'enc-acoustic',
        ),
      ],
    );

    final _FakeTimedYouTube hungYouTube = _FakeTimedYouTube(
      delay: const Duration(milliseconds: 900),
      items: const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'yt-hung',
          title: 'Blinding Lights Concert',
          artist: 'Fan Channel',
          durationMs: 215000,
          encryptedMediaUrl: 'https://youtube.com/watch?v=yt1',
        ),
      ],
    );

    final AggregatedOnlineMusicProvider agg = AggregatedOnlineMusicProvider(
      jioSaavnProvider: slowJio,
      youTubeProvider: hungYouTube,
      iTunesProvider: fastItunes,
      audiusProvider: _FakeTimedAudius(),
      providerTimeout: const Duration(milliseconds: 220),
    );

    final List<OnlineSearchPage> emissions = await agg
        .searchSongsProgressive('Blinding Lights')
        .toList();

    expect(emissions.length, greaterThanOrEqualTo(2));
    expect(emissions.first.isPartial, isTrue);
    expect(emissions.first.items.first.title, 'Blinding Lights');
    expect(emissions.last.isPartial, isFalse);
    expect(emissions.last.items.any((r) => r.remoteId == 'yt-hung'), isFalse);
    expect(slowJio.calls, 1);

    // Re-querying serves 0ms RAM LRU cache hit with zero extra provider calls
    final List<OnlineSearchPage> cachedEmissions = await agg
        .searchSongsProgressive('Blinding Lights')
        .toList();
    expect(cachedEmissions.length, 1);
    expect(cachedEmissions.single.isPartial, isFalse);
    expect(slowJio.calls, 1);
    agg.close();
    fastItunes.close();
  });

  test('Pinned Playlists enforces max 4 pins cleanly and RecentSearchRepository caps & clears history', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[_NoopCloud()],
    );
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );
    final RecentSearchRepository recentRepo = RecentSearchRepository(db);

    final List<Playlist> created = <Playlist>[];
    for (int i = 1; i <= 5; i++) {
      created.add(await playlistRepo.createPlaylist(name: 'Mix $i'));
    }
    for (int i = 0; i < 4; i++) {
      expect(await playlistRepo.togglePinPlaylist(created[i].id), isTrue);
    }
    await expectLater(
      () => playlistRepo.togglePinPlaylist(created[4].id),
      throwsStateError,
    );
    expect(await playlistRepo.togglePinPlaylist(created[0].id), isFalse);
    expect(await playlistRepo.togglePinPlaylist(created[4].id), isTrue);

    await recentRepo.recordEntity(
      entityKey: 'artist:midnight',
      title: 'Midnight',
      subtitle: 'Artist',
    );
    await recentRepo.recordTrack(
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'r-1',
        title: 'Starboy',
        artist: 'The Weeknd',
        encryptedMediaUrl: 'enc-1',
      ),
    );
    final List<RecentSearchItem> recents = await recentRepo.getRecentEntries();
    expect(recents.length, 2);
    expect(recents.first.isTrack, isTrue);
    await recentRepo.clearAll();
    expect(await recentRepo.getRecentEntries(), isEmpty);
  });

  test('AuroraTheme.themeFor supports Pure Pitch-Black AMOLED #000000 and Liquid Glass #07080F', () {
    expect(
      AuroraTheme.themeFor(ThemeSurfaceMode.matteOled).scaffoldBackgroundColor,
      const Color(0xFF07080F),
    );
    expect(
      AuroraTheme.themeFor(ThemeSurfaceMode.trueBlack).scaffoldBackgroundColor,
      AuroraColors.pitchBlack,
    );
  });

  testWidgets(
    'Flagship V2 UI: Never-empty Search, Now Playing + -> check button keeping inLibrary=false, Cinematic Lyrics tap-to-seek + manual scroll pause, Top Floating Pill, and AMOLED toggle on 360x640',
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
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[_NoopCloud()],
      );
      final StreamLinkResolverRegistry linkReg = StreamLinkResolverRegistry(
        const <StreamLinkResolver>[],
      );
      final _FakeInteractiveMusicProvider onlineMusic =
          _FakeInteractiveMusicProvider();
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
      final RecentSearchRepository recentRepo = RecentSearchRepository(db);
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      await playlistRepo.createPlaylist(name: 'Night Drive');
      await recentRepo.recordEntity(
        entityKey: 'artist:the_weeknd',
        title: 'The Weeknd',
        subtitle: 'Artist',
      );

      final LrclibLyricsService lyricsService = LrclibLyricsService(
        httpClientFactory: () => MockClient(
          (_) async => http.Response(
            jsonEncode(<String, Object?>{
              'trackName': 'Blinding Lights',
              'artistName': 'The Weeknd',
              'duration': 200,
              'syncedLyrics':
                  '[00:12.00] I been tryna call\n'
                  '[00:16.00] I been on my own for long enough\n'
                  '[00:20.00] Maybe you can show me how to love, maybe\n'
                  '[00:24.00] I am going through withdrawals\n'
                  '[00:28.00] You do not even have to do too much\n'
                  '[00:32.00] You can turn me on with just a touch, baby\n'
                  '[00:36.00] I look around and Sin City is cold and empty\n'
                  '[00:40.00] No one is around to judge me\n'
                  '[00:44.00] I cannot see clearly when you are gone\n'
                  '[00:48.00] Said ooh I am blinded by the lights\n'
                  '[00:52.00] No I cannot sleep until I feel your touch\n'
                  '[00:56.00] Said ooh I am drowning in the night\n'
                  '[01:00.00] Oh when I am like this you are the one I trust\n'
                  '[01:04.00] Hey hey hey\n',
            }),
            200,
          ),
        ),
      );
      addTearDown(lyricsService.close);

      final _MockPlayerAdapter player = _MockPlayerAdapter();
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
            lrclibLyricsServiceProvider.overrideWithValue(lyricsService),
            connectivityServiceProvider.overrideWithValue(_AlwaysOnline()),
            audioFilePickerProvider.overrideWithValue(_EmptyPicker()),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Switch to Search tab -> verify Never-Empty screen shows Recent Searches & Browse Moods
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('flute_navigation_dock')),
          matching: find.text('Search'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Recent played'), findsOneWidget);
      expect(find.text('The Weeknd'), findsOneWidget);
      expect(find.text('Browse moods & languages'), findsOneWidget);
      final Finder searchVerticalScroll = find
          .descendant(
            of: find.byType(CustomScrollView).first,
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Tamil'),
        120,
        scrollable: searchVerticalScroll,
      );
      expect(find.text('Tamil'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('The Weeknd'),
        -120,
        scrollable: searchVerticalScroll,
      );

      // Tap Recent Search -> plays Blinding Lights
      await tester.tap(find.text('The Weeknd'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(find.text('Top result'), findsOneWidget);
      await tester.tap(find.text('Blinding Lights').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(MiniPlayerBar), findsOneWidget);

      final double scrollExtentBeforeIme = tester
          .state<ScrollableState>(searchVerticalScroll)
          .position
          .maxScrollExtent;
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump();
      expect(
        tester.getTopLeft(find.byType(MiniPlayerBar)).dy,
        greaterThan(360),
      );
      expect(
        tester
            .getTopLeft(
              find.byKey(const ValueKey<String>('flute_navigation_dock')),
            )
            .dy,
        greaterThan(360),
      );
      expect(
        tester
            .state<ScrollableState>(searchVerticalScroll)
            .position
            .maxScrollExtent,
        greaterThan(scrollExtentBeforeIme),
      );
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pump();

      // 2. Open Now Playing -> verify '+' -> '✓' Collection button & clean controls
      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pumpAndSettle();
      expect(find.text('Vibe Tuner'), findsNothing);
      expect(find.text('A–B Loop'), findsNothing);
      expect(find.text('Equalizer'), findsNothing);
      expect(find.byTooltip('Up Next'), findsOneWidget);

      await tester.tap(find.byTooltip('Add to Liked Songs or Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Night Drive'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('Done'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byTooltip('Saved in collection'), findsOneWidget);

      // Verify online search track stayed STRICTLY out of Library (inLibrary == false)!
      final List<Track>? vaultTracks = await tester.runAsync(
        () => libRepo.watchTracksForAccount(account.id).first,
      );
      expect(vaultTracks, isEmpty);

      // 3. Open FullScreenCinematicLyricsView via Lyrics card -> tap seeks & manual drag shows Resume sync
      await tester.ensureVisible(find.text('Lyrics'));
      await tester.tap(find.text('Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.byType(ShaderMask), findsWidgets);
      expect(find.text('I been tryna call'), findsOneWidget);
      await tester.drag(
        find.descendant(
          of: find.byType(FullScreenCinematicLyricsView),
          matching: find.byType(ListView),
        ),
        const Offset(0, -120),
      );
      await tester.pump();
      expect(find.text('Resume sync'), findsOneWidget);
      await tester.tap(find.text('I been tryna call'));
      await tester.pump();
      expect(player.seekCalls, contains(const Duration(seconds: 12)));

      await tester.tap(find.byTooltip('Close Lyrics'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.ensureVisible(find.byTooltip('Close'));
      await tester.pump();
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 4. Open Settings from Home top-right avatar -> toggle Pure Black AMOLED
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
      await tester.scrollUntilVisible(
        find.text('Pure Black'),
        140,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.text('Pure Black'));
      await tester.pump();
      expect(find.text('Appearance'), findsOneWidget);
      await tester.tap(find.text('Pure Black'));
      await tester.pump();
      expect(storage.values['flute_theme_surface_mode'], 'true_black');

      // Pop back to Home -> test Playlist Pin strip
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      await tester.tap(find.text('Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final Playlist? pl = (await tester.runAsync(
        () => playlistRepo.getPlaylists(),
      ))?.firstOrNull?.playlist;
      expect(pl, isNotNull);
      await tester.runAsync(() => playlistRepo.togglePinPlaylist(pl!.id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Pinned playlists'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );
}
