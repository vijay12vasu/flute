import 'dart:async';

import 'package:drift/drift.dart' hide isNull;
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
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/mini_player_bar.dart';
import 'package:flute/main.dart';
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

class _Phase7CloudProvider implements CloudStorageProvider {
  final Map<String, String> metadataFiles = <String, String>{};
  final Map<String, String> renamed = <String, String>{};
  final List<String> deletedIds = <String>[];
  final List<CloudAudioFile> remoteFiles = <CloudAudioFile>[
    const CloudAudioFile(
      remoteFileId: 'drive-track-1',
      cloudType: CloudProviderType.googleDrive,
      fileName: 'drive_song.mp3',
      title: 'Drive Baseline Song',
      durationMs: 180000,
    ),
  ];
  final List<String> uploadedFileNames = <String>[];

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
  Future<CloudAccountProfile?> getCurrentAccount() async =>
      const CloudAccountProfile(
        providerType: CloudProviderType.googleDrive,
        accountId: 'acc-1',
        email: 'user@flute.test',
        displayName: 'Flute Listener',
        rootFolderId: 'locked-folder',
      );

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/$remoteFileId'),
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
  Future<CloudAccountProfile> signIn() async => (await getCurrentAccount())!;

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    uploadedFileNames.add(request.fileName);
    final List<int> bytes = <int>[];
    if (request.streamFactory != null) {
      await for (final List<int> chunk in request.streamFactory!()) {
        bytes.addAll(chunk);
        onProgress?.call(bytes.length, request.fileSizeBytes ?? bytes.length);
      }
    }
    final CloudAudioFile created = CloudAudioFile(
      remoteFileId: 'drive-yt-${uploadedFileNames.length}',
      cloudType: CloudProviderType.googleDrive,
      fileName: request.fileName,
      title: request.title ?? request.fileName,
      durationMs: request.durationMs,
      mimeType: request.mimeType ?? 'audio/mp4',
      fileSizeBytes: bytes.length,
      sourceUrl: request.externalSourceUrl,
    );
    remoteFiles.add(created);
    return created;
  }
}

class _EmptyFilePicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
}

class _FakeYouTubeLinkResolver implements StreamLinkResolver {
  int streamResolutions = 0;
  Completer<void>? uploadGate;
  final List<int> payload = List<int>.generate(256, (int i) => i % 256);

  @override
  String get sourceType => TrackSourceTypes.youtube;

  @override
  void clearCache() {}

  @override
  bool canHandle(Uri uri) =>
      uri.host.contains('youtu.be') || uri.host.contains('youtube.com');

  @override
  Future<StreamLinkMetadata> fetchMetadata(Uri uri) async {
    return const StreamLinkMetadata(
      sourceType: TrackSourceTypes.youtube,
      canonicalUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      remoteId: 'yt:dQw4w9WgXcQ',
      title: 'Aurora Synth Live',
      durationMs: 210000,
      mimeType: 'audio/mp4',
    );
  }

  @override
  Future<ResolvedAudioStream> resolveAudioStream(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async {
    streamResolutions += 1;
    if (uploadGate != null && !uploadGate!.isCompleted) {
      await uploadGate!.future;
    }
    return ResolvedAudioStream(
      streamUri: Uri.parse(
        'https://audio-only.googlevideo.com/playback?n=$streamResolutions',
      ),
      contentLength: payload.length,
      contentType: 'audio/mp4',
      byteStreamFactory: (int start, int end) {
        final int clampedEnd = end.clamp(start, payload.length);
        return Stream<List<int>>.value(payload.sublist(start, clampedEnd));
      },
    );
  }

  @override
  Future<String> resolveAudioStreamUrl(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async => (await resolveAudioStream(
    sourceUrl,
    quality: quality,
    forceRefresh: forceRefresh,
  )).streamUri.toString();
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
  Duration? get duration => const Duration(minutes: 3, seconds: 30);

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
    _dur.add(const Duration(minutes: 3, seconds: 30));
    return const Duration(minutes: 3, seconds: 30);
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
    'LibraryScreen removes Paste YouTube Link button while still playing, renaming, and removing legacy youtube rows without Drive API calls',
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

      final _Phase7CloudProvider cloud = _Phase7CloudProvider();
      final CloudProviderRegistry cloudRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final _FakeYouTubeLinkResolver ytResolver = _FakeYouTubeLinkResolver();
      final StreamLinkResolverRegistry linkRegistry =
          StreamLinkResolverRegistry(<StreamLinkResolver>[ytResolver]);
      final _StubPlayerAdapter player = _StubPlayerAdapter();

      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: cloudRegistry,
        streamLinks: linkRegistry,
      );
      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      // Seed a legacy `'youtube'` row to verify backward compatibility after UI cleanup.
      await db
          .into(db.tracks)
          .insert(
            TracksCompanion(
              cloudAccountId: Value<int>(account.id),
              cloudType: const Value<CloudProviderType>(
                CloudProviderType.googleDrive,
              ),
              remoteFileId: const Value<String>('yt:dQw4w9WgXcQ'),
              title: const Value<String>('Aurora Synth Live'),
              durationMs: const Value<int?>(210000),
              mimeType: const Value<String?>('audio/mp4'),
              sourceType: const Value<String>(TrackSourceTypes.youtube),
              sourceUrl: const Value<String?>(
                'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
              ),
            ),
          );

      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: LibraryStreamSourceResolver(libRepo),
        playerAdapter: player,
        queueManager: QueueManager(),
        onTrackStarted: (track) => libRepo.recordTrackPlayed(track.trackId),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(cloudRegistry),
            streamLinkResolverRegistryProvider.overrideWithValue(linkRegistry),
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
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();

      // 1. Verify Paste YouTube Link button is removed from Library UI
      expect(find.text('Paste YouTube Link'), findsNothing);
      expect(find.text('Aurora Synth Live'), findsOneWidget);
      expect(find.byTooltip('YouTube Audio Link'), findsOneWidget);

      // 2. Play legacy YouTube track -> still resolves via StreamLinkResolver
      await tester.tap(find.text('Aurora Synth Live'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1900)),
      );
      await tester.pump();
      expect(ytResolver.streamResolutions, 1);
      expect(
        player.lastLoadedUri.toString(),
        contains('audio-only.googlevideo.com'),
      );

      await tester.tap(find.byType(MiniPlayerBar));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(find.text('YouTube • Online Audio'), findsNothing);
      expect(find.text('Aurora Synth Live'), findsWidgets);
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();

      // 3. Rename legacy YouTube track locally without calling Drive API
      final Finder ytRow = find.ancestor(
        of: find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.text('Aurora Synth Live'),
        ),
        matching: find.byType(Dismissible),
      );
      await tester.tap(
        find.descendant(of: ytRow, matching: find.byTooltip('Track options')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Rename Song'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField).last, 'Aurora Live Cut');
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(cloud.renamed, isEmpty);

      // 4. Remove legacy YouTube track locally without calling Drive deleteFile
      final Finder renamedRow = find.ancestor(
        of: find.descendant(
          of: find.byType(RefreshIndicator),
          matching: find.text('Aurora Live Cut'),
        ),
        matching: find.byType(Dismissible),
      );
      await tester.tap(
        find.descendant(
          of: renamedRow,
          matching: find.byTooltip('Track options'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Remove from Library'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(cloud.deletedIds, isEmpty);
      expect(find.text('Aurora Live Cut'), findsNothing);

      expect(tester.takeException(), isNull);
    },
  );
}
