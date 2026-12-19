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
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/main.dart';

class _TestCloudProvider implements CloudStorageProvider {
  bool signedIn = false;
  final Map<String, String> metadataFiles = <String, String>{};
  List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'drive-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'aurora.mp3',
      title: 'Aurora Skies',
      artist: 'Zeta',
      album: 'Midnight',
      durationMs: 180000,
    ),
    const CloudAudioFile(
      remoteFileId: 'drive-2',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'nebula.flac',
      title: 'Blue Nebula',
      artist: 'Alpha',
      album: 'Cosmos',
      durationMs: 210000,
    ),
  ];

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {
    remoteFiles = remoteFiles
        .where((CloudAudioFile f) => f.remoteFileId != remoteFileId)
        .toList();
  }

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
      const CloudStorageQuota(usedBytes: 1610612736, limitBytes: 16106127360);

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
      accountId: 'acc-1',
      email: 'user@flute.test',
      displayName: 'Flute User',
      rootFolderId: 'locked-folder',
    );
  }

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/$remoteFileId?alt=media'),
      headers: const <String, String>{'Authorization': 'Bearer mock'},
    );
  }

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
  Future<CloudAccountProfile> signIn() async {
    signedIn = true;
    return (await getCurrentAccount())!;
  }

  @override
  Future<void> signOut() async {
    signedIn = false;
  }

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    onProgress?.call(512, 1024);
    onProgress?.call(1024, 1024);
    final CloudAudioFile created = CloudAudioFile(
      remoteFileId: 'uploaded-${request.fileName}',
      cloudType: CloudProviderType.googleDrive,
      fileName: request.fileName,
      title: request.title ?? 'Uploaded Track',
      artist: 'Cloud Artist',
      durationMs: 120000,
    );
    remoteFiles = <CloudAudioFile>[...remoteFiles, created];
    return created;
  }
}

class _FakeAudioFilePicker implements AudioFilePicker {
  List<CloudUploadRequest> filesToReturn = const <CloudUploadRequest>[];

  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async => filesToReturn;
}

class _TestPlayerAdapter implements AudioPlayerAdapter {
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
  Duration _dur = const Duration(seconds: 180);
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
  Duration? get duration => _dur;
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
    _dur = const Duration(seconds: 180);
    _state = FluteProcessingState.ready;
    _proc.add(_state);
    _durCtrl.add(_dur);
    return _dur;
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
    _pos = Duration.zero;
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

class _AlwaysOnlineConnectivityService implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

Future<ProviderScope> _buildTestApp({
  required AppDatabase db,
  required _TestCloudProvider cloud,
  required _FakeAudioFilePicker picker,
  required _TestPlayerAdapter player,
}) async {
  final CloudProviderRegistry registry = CloudProviderRegistry(
    <CloudStorageProvider>[cloud],
  );
  final LibraryRepository libRepo = LibraryRepository(
    database: db,
    registry: registry,
  );
  final FluteAudioHandler handler = FluteAudioHandler(
    streamResolver: LibraryStreamSourceResolver(libRepo),
    playerAdapter: player,
    queueManager: QueueManager(),
  );

  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      cloudProviderRegistryProvider.overrideWithValue(registry),
      audioFilePickerProvider.overrideWithValue(picker),
      connectivityServiceProvider.overrideWithValue(
        _AlwaysOnlineConnectivityService(),
      ),
      audioHandlerProvider.overrideWith((Ref ref) {
        ref.onDispose(handler.dispose);
        return handler;
      }),
    ],
    child: const FluteApp(),
  );
}

void main() {
  testWidgets(
    'Onboarding clearly separates Guest and personal Cloud on 360x640',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final _TestCloudProvider cloud = _TestCloudProvider();
      final _FakeAudioFilePicker picker = _FakeAudioFilePicker();
      final _TestPlayerAdapter player = _TestPlayerAdapter();

      await tester.pumpWidget(
        await _buildTestApp(
          db: db,
          cloud: cloud,
          picker: picker,
          player: player,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(AppConfig.appName), findsOneWidget);
      expect(find.text(AppConfig.appTagline), findsOneWidget);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('Continue as Guest'), findsOneWidget);
      expect(find.textContaining('Private Google Drive Vault'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Connected flow: Library search/sort/upload, Playlists CRUD, Mini-Player, Now Playing, and Up Next',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final _TestCloudProvider cloud = _TestCloudProvider();
      final _FakeAudioFilePicker picker = _FakeAudioFilePicker()
        ..filesToReturn = const <CloudUploadRequest>[
          CloudUploadRequest(
            sourceFilePath: '/tmp/midnight.mp3',
            fileName: 'midnight.mp3',
            title: 'Midnight Echo',
          ),
        ];
      final _TestPlayerAdapter player = _TestPlayerAdapter();

      await tester.pumpWidget(
        await _buildTestApp(
          db: db,
          cloud: cloud,
          picker: picker,
          player: player,
        ),
      );
      await tester.pumpAndSettle();

      // Connect Google Drive from Onboarding -> lands on Home, switch to Library Vault
      await tester.ensureVisible(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();

      // Connected Library screen renders synced tracks
      expect(find.text('Library'), findsWidgets);
      expect(find.text('Aurora Skies'), findsOneWidget);
      expect(find.text('Blue Nebula'), findsOneWidget);

      // Search filters track list
      await tester.enterText(find.byType(TextField), 'Nebula');
      await tester.pumpAndSettle();
      expect(find.text('Blue Nebula'), findsOneWidget);
      expect(find.text('Aurora Skies'), findsNothing);

      // Clear search & sort A–Z via Sort menu
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Sort:'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A–Z'));
      await tester.pumpAndSettle();
      expect(find.text('Aurora Skies'), findsOneWidget);

      // Upload MP3 shows post-upload local copy deletion notice
      await tester.tap(find.text('Upload MP3'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('safe to delete the local copy from your phone'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Midnight Echo'),
        120,
        scrollable: find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      expect(find.text('Midnight Echo'), findsOneWidget);

      // Scroll back up to and tap track to start playback and reveal floating Mini-Player
      await tester.scrollUntilVisible(
        find.text('Aurora Skies'),
        -120,
        scrollable: find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Aurora Skies'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byTooltip('Pause'), findsOneWidget);
      expect(find.byTooltip('Next Track'), findsOneWidget);

      // Tap Mini-Player to open Now Playing screen
      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('MIDNIGHT'), findsOneWidget);
      expect(find.byTooltip('Shuffle'), findsOneWidget);
      expect(find.byTooltip('Repeat Mode'), findsOneWidget);

      // Open Up Next Queue Sheet via single top-right Queue icon
      await tester.tap(find.byTooltip('Up Next'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Up Next'), findsOneWidget);

      // Close Up Next sheet & Now Playing
      await tester.tapAt(const Offset(180, 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Switch to Playlists tab and create a playlist
      await tester.tap(find.text('Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('New'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField).last, 'Drive Mix');
      await tester.tap(find.text('Create'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('Drive Mix'), findsOneWidget);
      expect(
        cloud.metadataFiles.containsKey(AppConfig.playlistsBackupFileName),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'Onboarding and Library render cleanly on standard 412x915 screen',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final _TestCloudProvider cloud = _TestCloudProvider();
      final _FakeAudioFilePicker picker = _FakeAudioFilePicker();
      final _TestPlayerAdapter player = _TestPlayerAdapter();

      await tester.pumpWidget(
        await _buildTestApp(
          db: db,
          cloud: cloud,
          picker: picker,
          player: player,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Continue with Google'), findsOneWidget);
      await tester.ensureVisible(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();

      expect(find.text('Aurora Skies'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
