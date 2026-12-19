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
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/main.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';

class _InMemorySecureStorage implements SecureStorageService {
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

class _OnlineConnectivity implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

class _EmptyPicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
}

class _Phase8CloudProvider implements CloudStorageProvider {
  bool signedIn = false;
  int signInCount = 0;
  int signOutCount = 0;
  final Map<String, String> metadataFiles = <String, String>{};
  final List<String> deletedIds = <String>[];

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
  ) async => throw UnimplementedError();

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
  Future<CloudAccountProfile?> getCurrentAccount() async {
    if (!signedIn) {
      return null;
    }
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-p8',
      email: 'user@gmail.com',
      displayName: 'Flute User',
      rootFolderId: 'locked-folder',
    );
  }

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async => const <CloudAudioFile>[
    CloudAudioFile(
      remoteFileId: 'drive-track-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'cloud_tune.mp3',
      title: 'Cloud Baseline',
      durationMs: 180000,
    ),
  ];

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
  Future<CloudAccountProfile> signIn() async {
    signInCount += 1;
    signedIn = true;
    return (await getCurrentAccount())!;
  }

  @override
  Future<void> signOut() async {
    signOutCount += 1;
    signedIn = false;
  }

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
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
  int stopCalls = 0;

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
    stopCalls += 1;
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
    'Settings persists Audio Quality / Network Mode and Log Out / Switch Account stops playback, wipes local Drift cache without Drive delete, and returns to Connect screen',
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

      final _InMemorySecureStorage secureStorage = _InMemorySecureStorage();
      final _Phase8CloudProvider cloud = _Phase8CloudProvider();
      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _StubPlayerAdapter player = _StubPlayerAdapter();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureStorageServiceProvider.overrideWithValue(secureStorage),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            streamLinkResolverRegistryProvider.overrideWithValue(
              StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
            ),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
            audioFilePickerProvider.overrideWithValue(_EmptyPicker()),
            audioHandlerProvider.overrideWith((Ref ref) {
              final LibraryRepository libRepo = ref.read(
                libraryRepositoryProvider,
              );
              final FluteAudioHandler handler = FluteAudioHandler(
                streamResolver: LibraryStreamSourceResolver(libRepo),
                playerAdapter: player,
                queueManager: QueueManager(),
              );
              ref.onDispose(handler.dispose);
              return handler;
            }),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Sign in interactively via Onboarding -> switch to Library tab -> track loads
      await tester.ensureVisible(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      expect(cloud.signInCount, 1);
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      expect(find.text('Cloud Baseline'), findsOneWidget);

      // Start playing a track so Logout proves it stops active playback
      await tester.tap(find.text('Cloud Baseline'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(player.playing, isTrue);

      // Open Settings -> toggle Audio Quality Mode to Low Data
      await tester.tap(find.byTooltip('Account & Settings').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      await tester.scrollUntilVisible(
        find.text('Audio Quality / Network Mode'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Audio Quality / Network Mode'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Low Data'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.text('Low Data'));
      await tester.pump();
      await tester.tap(find.text('Low Data'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(secureStorage.values['flute_audio_quality_mode'], 'low_data');

      // Scroll to Log Out / Switch Account and confirm dialog
      await tester.scrollUntilVisible(
        find.text('Log Out / Switch Account'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(find.text('Log Out / Switch Account'));
      await tester.pump();
      await tester.tap(find.text('Log Out / Switch Account'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Log Out & Switch Account?'), findsOneWidget);
      await tester.tap(find.text('Log Out'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // Stopped playback, called cloud.signOut(), cleared Drift, zero Drive deletions, back on Onboarding
      expect(player.stopCalls, greaterThanOrEqualTo(1));
      expect(cloud.signOutCount, 1);
      expect(cloud.deletedIds, isEmpty);
      expect(await db.select(db.tracks).get(), isEmpty);
      expect(find.text('Sign in with Google'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );
}
