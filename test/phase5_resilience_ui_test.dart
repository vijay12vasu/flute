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
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/main.dart';

class _ToggleableConnectivityService implements ConnectivityService {
  bool online = false;
  final StreamController<bool> _ctrl = StreamController<bool>.broadcast();

  @override
  Future<bool> checkOnline() async {
    _ctrl.add(online);
    return online;
  }

  @override
  void dispose() {
    _ctrl.close();
  }

  @override
  Stream<bool> get onStatusChanged => _ctrl.stream;
}

class _ResilienceCloudProvider implements CloudStorageProvider {
  final Set<String> missingIds = <String>{};
  final List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'missing-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'deleted_song.mp3',
      title: 'Deleted Song',
      artist: 'Cloud',
    ),
    const CloudAudioFile(
      remoteFileId: 'valid-2',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'surviving_song.mp3',
      title: 'Surviving Song',
      artist: 'Cloud',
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
  ) async => throw UnimplementedError();

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: 100);

  @override
  Future<String> ensureRootFolder() async => 'locked-folder';

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async {
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-1',
      email: 'user@flute.test',
      displayName: 'Flute User',
      rootFolderId: 'locked-folder',
    );
  }

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    if (missingIds.contains(remoteFileId)) {
      throw CloudStorageException(
        'File "$remoteFileId" was not found (404).',
        code: 'gdrive_api_404',
      );
    }
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/$remoteFileId?alt=media'),
      headers: const <String, String>{'Authorization': 'Bearer token'},
    );
  }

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

class _ResiliencePlayerAdapter implements AudioPlayerAdapter {
  final StreamController<FluteProcessingState> _proc =
      StreamController<FluteProcessingState>.broadcast();
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _bufCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<AudioPlayerError> _errCtrl =
      StreamController<AudioPlayerError>.broadcast();

  bool _playing = false;
  Duration _pos = Duration.zero;
  FluteProcessingState _state = FluteProcessingState.idle;

  @override
  Stream<FluteProcessingState> get processingStateStream => _proc.stream;
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration> get bufferedPositionStream => _bufCtrl.stream;
  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;
  @override
  Stream<AudioPlayerError> get errorStream => _errCtrl.stream;

  @override
  Duration get position => _pos;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(seconds: 120);
  @override
  bool get playing => _playing;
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
    _pos = initialPosition ?? Duration.zero;
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    return duration;
  }

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _state = FluteProcessingState.idle;
    _playingCtrl.add(false);
    _proc.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    _pos = position;
    _posCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> dispose() async {
    await _proc.close();
    await _playingCtrl.close();
    await _posCtrl.close();
    await _bufCtrl.close();
    await _durCtrl.close();
    await _errCtrl.close();
  }
}

void main() {
  testWidgets(
    'Offline banner renders and a tapped missing track stays selected for retry',
    (WidgetTester tester) async {
      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));

      final _ToggleableConnectivityService connectivity =
          _ToggleableConnectivityService();
      final _ResilienceCloudProvider cloud = _ResilienceCloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: registry,
      );

      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      // Mark first track missing on Drive after sync
      cloud.missingIds.add('missing-1');

      final _ResiliencePlayerAdapter player = _ResiliencePlayerAdapter();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
        onMissingTrack: (PlayableTrack track) => libRepo.deleteTrackByRemoteId(
          cloudType: track.cloudType,
          remoteFileId: track.remoteFileId,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            connectivityServiceProvider.overrideWithValue(connectivity),
            audioHandlerProvider.overrideWith((Ref ref) {
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Offline banner is visible with Retry and Dismiss
      expect(
        find.text(
          'Offline — Cloud & online songs require internet. Local MP3s stay playable.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);

      // Dismissing hides banner
      await tester.tap(find.byTooltip('Dismiss offline notice'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Offline — Cloud & online songs require internet. Local MP3s stay playable.',
        ),
        findsNothing,
      );

      // Re-checking while still offline keeps banner hidden until transition,
      // then coming back online + tapping missing track triggers 404 skip SnackBar
      connectivity.online = true;
      await connectivity.checkOnline();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deleted Song'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('Deleted Song'), findsWidgets);
      expect(find.textContaining('Tap to retry'), findsOneWidget);
      expect(find.text('Surviving Song'), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
