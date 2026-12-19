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
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/features/playlists/presentation/smart_playlist_detail_screen.dart';
import 'package:flute/main.dart';

class _OnlineConnectivity implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => true;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

class _StubFilePicker implements AudioFilePicker {
  List<CloudUploadRequest> nextPick = const <CloudUploadRequest>[];

  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async => nextPick;
}

class _EverydayCloudProvider implements CloudStorageProvider {
  final Map<String, String> metadata = <String, String>{};
  final List<String> deletedIds = <String>[];
  final Map<String, String> renamed = <String, String>{};
  List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'id-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'zebra_track.mp3',
      title: 'Zebra Track',
      artist: 'Hidden Artist',
      durationMs: 240000,
      fileSizeBytes: 4000,
    ),
    const CloudAudioFile(
      remoteFileId: 'id-2',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'alpha_song.mp3',
      title: 'Alpha Song',
      artist: 'Hidden Artist 2',
      durationMs: 120000,
      fileSizeBytes: 2000,
    ),
  ];

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {
    deletedIds.add(remoteFileId);
    remoteFiles = remoteFiles
        .where((CloudAudioFile f) => f.remoteFileId != remoteFileId)
        .toList();
  }

  @override
  Future<String> ensureRootFolder() async => 'locked-1';

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async =>
      const CloudAccountProfile(
        providerType: CloudProviderType.googleDrive,
        accountId: 'acc-1',
        email: 'user@flute.test',
        displayName: 'Listener',
        rootFolderId: 'locked-1',
      );

  @override
  Future<CloudStorageQuota> getStorageQuota() async => const CloudStorageQuota(
    usedBytes: 1610612736, // 1.50 GB
    limitBytes: 16106127360, // 15.00 GB
    driveUsedBytes: 536870912, // 512.0 MB
  );

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/$remoteFileId?alt=media'),
      headers: const <String, String>{'Authorization': 'Bearer token'},
    );
  }

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async => remoteFiles;

  @override
  Future<String?> loadMetadataFile({required String fileName}) async =>
      metadata[fileName];

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async {
    renamed[remoteFileId] = newTitle;
    return CloudAudioFile(
      remoteFileId: remoteFileId,
      cloudType: CloudProviderType.googleDrive,
      fileName: '$remoteFileId.mp3',
      title: newTitle,
    );
  }

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {
    metadata[fileName] = jsonContent;
  }

  @override
  Future<CloudAccountProfile> signIn() async => (await getCurrentAccount())!;

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    onProgress?.call(100, 100);
    final CloudAudioFile created = CloudAudioFile(
      remoteFileId: 'new-${request.fileName}',
      cloudType: CloudProviderType.googleDrive,
      fileName: request.fileName,
      title: request.title ?? request.fileName,
      fileSizeBytes: request.fileSizeBytes,
      durationMs: 90000,
    );
    remoteFiles = <CloudAudioFile>[...remoteFiles, created];
    return created;
  }
}

class _StubPlayerAdapter implements AudioPlayerAdapter {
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
  double _speed = 1.0;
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
  Duration? get duration => const Duration(seconds: 180);
  @override
  bool get playing => _playing;
  @override
  double get speed => _speed;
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
    _durCtrl.add(duration);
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
  Future<void> setSpeed(double speed) async {
    _speed = speed;
  }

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
    'Everyday controls: clean song-title UI, rename, delete, multi-select, swipe, sort, smart playlists, sleep timer, speed, duplicate guard, and storage meter',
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

      final _EverydayCloudProvider cloud = _EverydayCloudProvider();
      final _StubFilePicker picker = _StubFilePicker();
      final _StubPlayerAdapter player = _StubPlayerAdapter();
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

      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
        onMissingTrack: (PlayableTrack track) => libRepo.deleteTrackByRemoteId(
          cloudType: track.cloudType,
          remoteFileId: track.remoteFileId,
        ),
        onTrackStarted: (PlayableTrack track) =>
            libRepo.recordTrackPlayed(track.trackId),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(registry),
            connectivityServiceProvider.overrideWithValue(
              _OnlineConnectivity(),
            ),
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
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();

      // 1. Clean song-title UI (Artist clutter hidden, Duration shown)
      expect(find.text('Zebra Track'), findsOneWidget);
      expect(find.text('Alpha Song'), findsOneWidget);
      expect(find.textContaining('Hidden Artist'), findsNothing);
      expect(find.text('4:00'), findsOneWidget);

      // 2. Sort by Duration and A–Z via Sort menu
      await tester.tap(find.textContaining('Sort:'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Duration'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Sort:'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A–Z'));
      await tester.pumpAndSettle();

      // 3. Swipe right on Alpha Song -> Play Next
      await tester.drag(find.text('Alpha Song'), const Offset(300, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Playing "Alpha Song" next'), findsOneWidget);

      // 4. Duplicate Upload Guard dialog -> Skip Duplicates
      picker.nextPick = const <CloudUploadRequest>[
        CloudUploadRequest(
          sourceFilePath: '/tmp/alpha.mp3',
          fileName: 'Alpha Song.mp3',
          title: 'Alpha Song',
          fileSizeBytes: 2000,
        ),
        CloudUploadRequest(
          sourceFilePath: '/tmp/new_wave.mp3',
          fileName: 'New Wave.mp3',
          title: 'New Wave',
          fileSizeBytes: 7777,
        ),
      ];
      await tester.tap(find.text('Upload MP3'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Duplicate Songs Detected'), findsOneWidget);
      await tester.tap(find.text('Skip Duplicates'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('New Wave'), findsOneWidget);

      // Dismiss upload notice card so track rows sit comfortably above bottom bar
      final Finder dismissNotice = find.byTooltip('Dismiss notice');
      if (dismissNotice.evaluate().isNotEmpty) {
        await tester.tap(dismissNotice);
        await tester.pump();
      }

      // 5. Rename Song via three-dot menu
      await tester.tap(find.byTooltip('Track options').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Rename Song'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField).last, 'Alpha Renamed');
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Alpha Renamed'), findsWidgets);
      expect(cloud.renamed['id-2'], 'Alpha Renamed');

      // Allow top floating pill from previous actions to auto-dismiss before tapping top bar
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 200));

      // 6. Long-press multi-select batch bar (Select All -> Add to Queue)
      await tester.longPress(
        find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.text('Alpha Renamed'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tap(find.text('Select All'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('3 selected'), findsOneWidget);
      await tester.tap(find.text('Add to Queue'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('1 selected'), findsNothing);

      // 7. Delete from Cloud confirmation on New Wave
      final Finder libraryScrollable = find.descendant(
        of: find.byType(RefreshIndicator),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('New Wave'),
        100,
        scrollable: libraryScrollable,
      );
      await tester.pump();
      final Finder newWaveCard = find.ancestor(
        of: find.text('New Wave'),
        matching: find.byType(Dismissible),
      );
      await tester.tap(
        find.descendant(
          of: newWaveCard,
          matching: find.byTooltip('Track options'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Delete from Cloud'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Delete from Cloud'), findsWidgets);
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 350));
      expect(cloud.deletedIds, contains('new-New Wave.mp3'));

      // 8. Open Now Playing -> '+' Add to Collection (Liked Songs), Playback Speed, Sleep Timer
      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      await tester.tap(find.byTooltip('Add to Liked Songs or Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Liked Songs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Done'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byTooltip('Saved in collection'), findsOneWidget);

      await tester.tap(find.byTooltip('More options'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Playback Speed'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('1.5x'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.byTooltip('More options'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('1.5x'), findsOneWidget);
      await tester.tap(find.text('Sleep Timer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('End of Track'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Sleep: End of Track'), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 9. Playlists tab displays Favorites while keeping Most/Recently Played removed
      await tester.tap(find.text('Playlists'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Favorites'), findsOneWidget);
      expect(find.text('Recently Played'), findsNothing);
      expect(find.text('Most Played'), findsNothing);

      await tester.tap(find.text('Favorites'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(
        find.descendant(
          of: find.descendant(
            of: find.byType(SmartPlaylistDetailScreen),
            matching: find.byType(ListView),
          ),
          matching: find.text('Alpha Renamed'),
        ),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // 10. SettingsScreen displays Drive Storage Meter
      await tester.tap(find.text('Library'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byTooltip('Account & Settings').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.text('Cloud Storage Usage'), findsOneWidget);
      expect(find.text('1.50 GB used of 15.00 GB'), findsOneWidget);
      expect(find.text('10.0%'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
