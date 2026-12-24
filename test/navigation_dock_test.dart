import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/onboarding/presentation/connected_main_shell.dart';
import 'package:flute/features/onboarding/presentation/navigation_dock.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _OnlineConn implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;
  @override
  void dispose() {}
  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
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
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: null);
  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);
  @override
  Future<String> ensureRootFolder() async => 'root';
  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;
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
  Future<CloudAccountProfile> signIn() async => const CloudAccountProfile(
    providerType: CloudProviderType.googleDrive,
    accountId: 'acc',
    email: 'user@flute.test',
  );
  @override
  Future<void> signOut() async {}
  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
}

class _NoopOnline implements OnlineMusicProvider {
  @override
  String get providerId => 'noop';
  @override
  void clearCache() {}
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
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => const <Uri>[];
  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://example.com/a.mp3');
  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async =>
      ResolvedAudioStream(streamUri: Uri.parse('https://example.com/a.mp3'));
  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async =>
      throw UnimplementedError();
  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async => const OnlineSearchPage(
    items: <OnlineTrackResult>[],
    page: 1,
    hasMore: false,
    total: 0,
  );
}

class _NoopPlayer implements AudioPlayerAdapter {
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
  FluteProcessingState _state = FluteProcessingState.idle;
  bool _isPlaying = false;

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
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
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
  testWidgets('dock renders 3 tabs above safe area without overflow', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    int selected = 0;
    for (final Size size in const <Size>[Size(360, 640), Size(412, 915)]) {
      tester.view.physicalSize = size;
      selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) => Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                    child: NavigationDock(
                      selectedIndex: selected,
                      onSelect: (int index) => setState(() => selected = index),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Search'), findsOneWidget);
      expect(find.text('Playlists'), findsOneWidget);
      expect(find.text('Library'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('flute_navigation_tab_3')),
        findsNothing,
      );

      for (int i = 0; i < 3; i++) {
        final Finder tab = find.byKey(
          ValueKey<String>('flute_navigation_tab_$i'),
        );
        expect(tester.getSize(tab).height, greaterThanOrEqualTo(48));
        await tester.tap(tab);
        await tester.pumpAndSettle();
        expect(selected, i);
        expect(tester.takeException(), isNull);
      }
      expect(
        tester
            .getBottomRight(
              find.byKey(const ValueKey<String>('flute_navigation_dock')),
            )
            .dy,
        lessThanOrEqualTo(size.height - 24),
      );
    }
  });

  testWidgets(
    'ConnectedMainShell 3-tab dock sits beneath MiniPlayerBar without overlap on 360x640 and 412x915',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(db.close);
      });

      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[_NoopCloud()],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
        streamLinks: StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
        onlineMusic: _NoopOnline(),
      );
      final CloudAccount account = await libRepo.connectGuestSession();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: _NoopPlayer(),
        queueManager: QueueManager(),
      );
      addTearDown(handler.dispose);

      await handler.playTracks(const <PlayableTrack>[
        PlayableTrack(
          trackId: 1,
          cloudType: CloudProviderType.localDevice,
          remoteFileId: 'track-1',
          title: 'Moonlight',
          artist: 'Flute Artist',
          durationMs: 180000,
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            onlineMusicProvider.overrideWithValue(_NoopOnline()),
            connectivityServiceProvider.overrideWithValue(_OnlineConn()),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(home: ConnectedMainShell(account: account)),
        ),
      );
      await tester.pumpAndSettle();

      final Finder dock = find.byKey(
        const ValueKey<String>('flute_navigation_dock'),
      );
      expect(
        find.descendant(of: dock, matching: find.text('Home')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Search')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dock, matching: find.text('Playlists')),
        findsOneWidget,
      );
      expect(find.text('Library'), findsNothing);

      for (final Size size in const <Size>[Size(360, 640), Size(412, 915)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final Rect miniRect = tester.getRect(find.byType(MiniPlayerBar));
        final Rect dockRect = tester.getRect(dock);
        expect(miniRect.bottom, lessThanOrEqualTo(dockRect.top));
        expect(dockRect.bottom, lessThanOrEqualTo(size.height));
        expect(tester.takeException(), isNull);
      }
    },
  );
}
