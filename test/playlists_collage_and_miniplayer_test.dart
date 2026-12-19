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
import 'package:flute/core/widgets/online_track_artwork.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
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

class _CollageTestCloudProvider implements CloudStorageProvider {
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
      const CloudStorageQuota(usedBytes: 100, limitBytes: 1000);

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
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
}

class _CollageTestOnlineProvider implements OnlineMusicProvider {
  @override
  String get providerId => 'jiosaavn';

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  void clearCache() {}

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
    'PlaylistsScreen renders 2-column 2x2 cover collage grid with quick Play button, and MiniPlayerBar supports swipe-to-skip on 360x640',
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

      final _CollageTestCloudProvider cloud = _CollageTestCloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _CollageTestOnlineProvider onlineMusic =
          _CollageTestOnlineProvider();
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

      final List<Track> songs = <Track>[];
      for (int i = 1; i <= 4; i++) {
        songs.add(
          await libRepo.addOnlineTrack(
            cloudAccountId: account.id,
            cloudType: CloudProviderType.googleDrive,
            track: OnlineTrackResult(
              providerId: 'jiosaavn',
              remoteId: 'song-$i',
              title: 'Collage Track $i',
              encryptedMediaUrl: 'tok-$i',
              durationMs: 180000,
              artist: 'Artist $i',
              artworkUrl: 'https://c.saavncdn.com/$i/art$i-500x500.jpg',
            ),
          ),
        );
      }

      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: cloudRegistry,
      );
      final Playlist pl1 = await playlistRepo.createPlaylist(
        name: 'Night Vibes',
      );
      for (final Track t in songs) {
        await playlistRepo.addTrackToPlaylist(
          playlistId: pl1.id,
          trackId: t.id,
        );
      }
      await playlistRepo.createPlaylist(name: 'Empty Mix');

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
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open Playlists tab -> shows 2-column grid with Night Vibes (4-cover 2x2 collage) + Empty Mix
      await tester.tap(find.text('Playlists'));
      await tester.pumpAndSettle();

      // Center the playlist grid cleanly above the floating bottom dock
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
      await tester.pumpAndSettle();

      expect(find.byType(GridView), findsOneWidget);
      expect(find.text('Night Vibes'), findsOneWidget);
      expect(find.text('Empty Mix'), findsOneWidget);
      // 4 OnlineTrackArtwork tiles form the 2x2 collage for Night Vibes
      expect(find.byType(OnlineTrackArtwork), findsNWidgets(4));

      // Open Night Vibes playlist -> tap Play -> return to Playlists with MiniPlayerBar active
      await tester.tap(find.text('Night Vibes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Play').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(MiniPlayerBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Collage Track 1'),
        ),
        findsOneWidget,
      );

      // Swipe Left on floating pill MiniPlayerBar -> advances to Next Track (Collage Track 2)
      await tester.fling(
        find.byType(MiniPlayerBar),
        const Offset(-250, 0),
        900,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Collage Track 2'),
        ),
        findsOneWidget,
      );

      // Swipe Right on floating pill MiniPlayerBar -> returns to Previous Track (Collage Track 1)
      await tester.fling(find.byType(MiniPlayerBar), const Offset(250, 0), 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        find.descendant(
          of: find.byType(MiniPlayerBar),
          matching: find.text('Collage Track 1'),
        ),
        findsOneWidget,
      );

      expect(tester.takeException(), isNull);
    },
  );
}
