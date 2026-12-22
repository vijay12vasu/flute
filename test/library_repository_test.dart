import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/auto_backup_scheduler.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/features/onboarding/presentation/auth_session_provider.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';

class _FakeCloudProvider implements CloudStorageProvider {
  String folderId = 'folder-abc';
  List<CloudAudioFile> remoteFiles = <CloudAudioFile>[];
  final Map<String, Uint8List> headerBytesById = <String, Uint8List>{};
  final List<String> deletedRemoteIds = <String>[];
  final Map<String, String> renamedTitles = <String, String>{};
  final Map<String, String> metadataFiles = <String, String>{};
  CloudStorageQuota quotaToReturn = const CloudStorageQuota(
    usedBytes: 500,
    limitBytes: 1000,
    driveUsedBytes: 200,
  );
  final List<CloudUploadRequest> uploadedRequests = <CloudUploadRequest>[];
  final List<List<int>> uploadedPayloads = <List<int>>[];
  int? lastRequestedMaxBytes;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {
    deletedRemoteIds.add(remoteFileId);
    remoteFiles = remoteFiles
        .where((CloudAudioFile f) => f.remoteFileId != remoteFileId)
        .toList();
  }

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async {
    renamedTitles[remoteFileId] = newTitle;
    return CloudAudioFile(
      remoteFileId: remoteFileId,
      cloudType: CloudProviderType.googleDrive,
      fileName: '$remoteFileId.mp3',
      title: newTitle,
    );
  }

  @override
  Future<CloudStorageQuota> getStorageQuota() async => quotaToReturn;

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
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async {
    lastRequestedMaxBytes = maxBytes;
    return headerBytesById[remoteFileId] ?? Uint8List(0);
  }

  @override
  Future<String> ensureRootFolder() async => folderId;

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/stream/$remoteFileId'),
      headers: const <String, String>{'Authorization': 'Bearer fake'},
    );
  }

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async => remoteFiles;

  @override
  Future<CloudAccountProfile> signIn() async {
    return CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'user-1',
      email: 'user@example.com',
      displayName: 'User One',
      rootFolderId: folderId,
    );
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    uploadedRequests.add(request);
    final List<int> bytes = <int>[];
    if (request.streamFactory != null) {
      await for (final List<int> chunk in request.streamFactory!()) {
        bytes.addAll(chunk);
        onProgress?.call(bytes.length, request.fileSizeBytes ?? bytes.length);
      }
    } else {
      onProgress?.call(100, 100);
    }
    uploadedPayloads.add(bytes);
    final CloudAudioFile created = CloudAudioFile(
      remoteFileId: 'uploaded-${request.fileName}',
      cloudType: CloudProviderType.googleDrive,
      fileName: request.fileName,
      title: request.title ?? request.fileName,
      artist: request.artist,
      durationMs: request.durationMs,
      mimeType: request.mimeType ?? 'audio/mpeg',
      fileSizeBytes: bytes.isNotEmpty
          ? bytes.length
          : (request.fileSizeBytes ?? 100),
      sourceUrl: request.externalSourceUrl,
    );
    remoteFiles = <CloudAudioFile>[...remoteFiles, created];
    return created;
  }
}

void main() {
  late AppDatabase db;
  late _FakeCloudProvider fakeProvider;
  late CloudProviderRegistry registry;
  late LibraryRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    fakeProvider = _FakeCloudProvider();
    registry = CloudProviderRegistry(<CloudStorageProvider>[fakeProvider]);
    repository = LibraryRepository(database: db, registry: registry);
  });

  tearDown(() async {
    await db.close();
  });

  test('CloudProviderRegistry throws for unregistered providers', () {
    expect(registry.supports(CloudProviderType.googleDrive), isTrue);
    expect(registry.supports(CloudProviderType.dropbox), isFalse);
    expect(
      () => registry.resolve(CloudProviderType.dropbox),
      throwsA(
        isA<CloudStorageException>().having(
          (CloudStorageException e) => e.code,
          'code',
          'provider_not_registered',
        ),
      ),
    );
  });

  test(
    'LibraryRepository sync inserts, updates, and prunes tracks cleanly',
    () async {
      final CloudAccount account = await repository.connectAccount(
        CloudProviderType.googleDrive,
      );
      expect(account.accountEmail, 'user@example.com');
      expect(account.rootFolderId, 'folder-abc');

      fakeProvider.remoteFiles = const <CloudAudioFile>[
        CloudAudioFile(
          remoteFileId: 'remote-1',
          cloudType: CloudProviderType.googleDrive,
          fileName: 'song_a.mp3',
          title: 'Song A',
          artist: 'Artist 1',
          mimeType: 'audio/mpeg',
          fileSizeBytes: 1000,
        ),
        CloudAudioFile(
          remoteFileId: 'remote-2',
          cloudType: CloudProviderType.googleDrive,
          fileName: 'song_b.flac',
          title: 'Song B',
          artist: 'Artist 2',
          mimeType: 'audio/flac',
          fileSizeBytes: 2000,
        ),
      ];

      final LibrarySyncResult firstSync = await repository.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );
      expect(firstSync.totalRemoteCount, 2);
      expect(firstSync.prunedCount, 0);

      final List<Track> afterFirst = await repository.getTracksForAccount(
        account.id,
      );
      expect(afterFirst.length, 2);
      final int songAId = afterFirst
          .firstWhere((Track t) => t.remoteFileId == 'remote-1')
          .id;

      // Update remote-1 metadata, remove remote-2, add remote-3.
      fakeProvider.remoteFiles = const <CloudAudioFile>[
        CloudAudioFile(
          remoteFileId: 'remote-1',
          cloudType: CloudProviderType.googleDrive,
          fileName: 'song_a.mp3',
          title: 'Song A (Remastered)',
          artist: 'Artist 1',
          album: 'Aurora Album',
          mimeType: 'audio/mpeg',
          fileSizeBytes: 1050,
        ),
        CloudAudioFile(
          remoteFileId: 'remote-3',
          cloudType: CloudProviderType.googleDrive,
          fileName: 'song_c.opus',
          title: 'Song C',
          mimeType: 'audio/opus',
          fileSizeBytes: 3000,
        ),
      ];

      final LibrarySyncResult secondSync = await repository.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );
      expect(secondSync.totalRemoteCount, 2);
      expect(secondSync.prunedCount, 1);

      final List<Track> afterSecond = await repository.getTracksForAccount(
        account.id,
      );
      expect(afterSecond.map((Track t) => t.remoteFileId).toList(), <String>[
        'remote-1',
        'remote-3',
      ]);
      final Track updatedSongA = afterSecond.firstWhere(
        (Track t) => t.remoteFileId == 'remote-1',
      );
      expect(updatedSongA.id, songAId);
      expect(updatedSongA.title, 'Song A (Remastered)');
      expect(updatedSongA.album, 'Aurora Album');

      // Empty remote folder prunes all remaining tracks.
      fakeProvider.remoteFiles = const <CloudAudioFile>[];
      final LibrarySyncResult thirdSync = await repository.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );
      expect(thirdSync.prunedCount, 2);
      expect(await repository.getTracksForAccount(account.id), isEmpty);
    },
  );

  test(
    'LibraryRepository uploadAudioFiles persists metadata and emits progress',
    () async {
      final CloudAccount account = await repository.connectAccount(
        CloudProviderType.googleDrive,
      );
      final List<MultiUploadProgress> progressList = <MultiUploadProgress>[];

      final List<Track> tracks = await repository.uploadAudioFiles(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        requests: const <CloudUploadRequest>[
          CloudUploadRequest(
            sourceFilePath: 'dummy/a.mp3',
            fileName: 'a.mp3',
            title: 'Track A',
          ),
          CloudUploadRequest(
            sourceFilePath: 'dummy/b.wav',
            fileName: 'b.wav',
            title: 'Track B',
          ),
        ],
        onProgress: progressList.add,
      );

      expect(tracks.length, 2);
      expect(progressList.length, 2);
      expect(progressList[0].fileIndex, 0);
      expect(progressList[0].totalFiles, 2);
      expect(progressList[1].fileIndex, 1);
      expect(progressList[1].fileFraction, 1.0);
      expect((await repository.getTracksForAccount(account.id)).length, 2);
    },
  );

  test(
    'LibraryRepository sync enriches missing tags via 64KB header slice',
    () async {
      final CloudAccount account = await repository.connectAccount(
        CloudProviderType.googleDrive,
      );

      fakeProvider.remoteFiles = const <CloudAudioFile>[
        CloudAudioFile(
          remoteFileId: 'raw-1',
          cloudType: CloudProviderType.googleDrive,
          fileName: '04 - Solaris - Midnight_Sky.mp3',
          title: '04 - Solaris - Midnight_Sky',
          mimeType: 'audio/mpeg',
        ),
      ];

      await repository.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      expect(fakeProvider.lastRequestedMaxBytes, 65536);
      final List<Track> tracks = await repository.getTracksForAccount(
        account.id,
      );
      expect(tracks.single.title, 'Midnight Sky');
      expect(tracks.single.artist, 'Solaris');

      await repository.deleteTrackByRemoteId(
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'raw-1',
      );
      expect(await repository.getTracksForAccount(account.id), isEmpty);
    },
  );

  test('LibraryRepository renameTrack preserves custom titles on sync, deletes from cloud, tracks favorites/plays, detects duplicates, and reads quota', () async {
    final CloudAccount account = await repository.connectAccount(
      CloudProviderType.googleDrive,
    );

    fakeProvider.remoteFiles = const <CloudAudioFile>[
      CloudAudioFile(
        remoteFileId: 'r-1',
        cloudType: CloudProviderType.googleDrive,
        fileName: 'song_one.mp3',
        title: 'Song One',
        fileSizeBytes: 5000,
      ),
      CloudAudioFile(
        remoteFileId: 'r-2',
        cloudType: CloudProviderType.googleDrive,
        fileName: 'song_two.mp3',
        title: 'Song Two',
        fileSizeBytes: 8000,
      ),
    ];

    await repository.syncAccountLibrary(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
    );
    List<Track> tracks = await repository.getTracksForAccount(account.id);

    // Rename Song One and verify sync preserves custom title
    final Track renamed = await repository.renameTrack(
      track: tracks.first,
      newTitle: 'My Custom Title',
    );
    expect(renamed.title, 'My Custom Title');
    expect(renamed.hasCustomTitle, isTrue);
    expect(fakeProvider.renamedTitles['r-1'], 'My Custom Title');

    await repository.syncAccountLibrary(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
    );
    tracks = await repository.getTracksForAccount(account.id);
    expect(
      tracks.firstWhere((Track t) => t.remoteFileId == 'r-1').title,
      'My Custom Title',
    );

    // Favorites & play count smart streams
    expect(await repository.toggleFavorite(renamed.id), isTrue);
    await repository.recordTrackPlayed(renamed.id);
    await repository.recordTrackPlayed(renamed.id);

    final List<Track> favs = await repository
        .watchFavoriteTracks(account.id)
        .first;
    expect(favs.map((Track t) => t.id), <int>[renamed.id]);

    final List<Track> recent = await repository
        .watchRecentlyPlayedTracks(account.id)
        .first;
    expect(recent.first.id, renamed.id);

    final List<Track> most = await repository
        .watchMostPlayedTracks(account.id)
        .first;
    expect(most.first.playCount, 2);

    // Duplicate upload guard detects title or size match
    final DuplicateUploadAnalysis dupAnalysis = await repository
        .findDuplicateUploadMatches(
          cloudAccountId: account.id,
          requests: const <CloudUploadRequest>[
            CloudUploadRequest(
              sourceFilePath: '/tmp/dup.mp3',
              fileName: 'My Custom Title.mp3',
              title: 'my custom title',
              fileSizeBytes: 1234,
            ),
            CloudUploadRequest(
              sourceFilePath: '/tmp/fresh.mp3',
              fileName: 'Brand New Song.mp3',
              title: 'Brand New Song',
              fileSizeBytes: 9999,
            ),
          ],
        );
    expect(dupAnalysis.duplicates.length, 1);
    expect(dupAnalysis.uniqueRequests.single.fileName, 'Brand New Song.mp3');

    // Storage quota
    final CloudStorageQuota quota = await repository.getStorageQuota(
      CloudProviderType.googleDrive,
    );
    expect(quota.usedBytes, 500);
    expect(quota.limitBytes, 1000);

    // Delete from cloud removes remote and Drift row
    final Track toDelete = tracks.firstWhere(
      (Track t) => t.remoteFileId == 'r-2',
    );
    await repository.deleteTracks(<Track>[toDelete]);
    expect(fakeProvider.deletedRemoteIds, <String>['r-2']);
    expect(
      (await repository.getTracksForAccount(account.id))
          .map((Track t) => t.remoteFileId)
          .toList(),
      <String>['r-1'],
    );
  });

  test('LibraryRepository YouTube tracks upload audio-only into Drive Vault, guard duplicates, stream from Drive, and support legacy youtube restore', () async {
    final _MockYouTubeResolver mockYt = _MockYouTubeResolver();
    final LibraryRepository ytLib = LibraryRepository(
      database: db,
      registry: registry,
      streamLinks: StreamLinkResolverRegistry(<StreamLinkResolver>[mockYt]),
    );
    final CloudAccount account = await ytLib.connectAccount(
      CloudProviderType.googleDrive,
    );

    final List<(String, double?)> stages = <(String, double?)>[];
    final Track ytTrack = await ytLib.addYouTubeTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      rawUrl: 'https://youtu.be/dQw4w9WgXcQ',
      onProgress: (String stage, double? progress) {
        stages.add((stage, progress));
      },
    );
    expect(stages.first.$1, 'Fetching audio from YouTube...');
    expect(
      stages.any((entry) => entry.$1 == 'Saving to Flute Drive...'),
      isTrue,
    );
    expect(fakeProvider.uploadedRequests, hasLength(1));
    expect(
      fakeProvider.uploadedRequests.single.fileName,
      'Midnight Neon Pulse.m4a',
    );
    expect(fakeProvider.uploadedPayloads.single, mockYt.audioPayload);
    expect(ytTrack.sourceType, TrackSourceTypes.cloud);
    expect(ytTrack.remoteFileId, 'uploaded-Midnight Neon Pulse.m4a');
    expect(ytTrack.sourceUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    expect(ytTrack.title, 'Midnight Neon Pulse');
    expect(ytTrack.durationMs, 195000);

    // Duplicate YouTube URL guard rejects second add
    await expectLater(
      () => ytLib.addYouTubeTrack(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
        rawUrl: 'https://music.youtube.com/watch?v=dQw4w9WgXcQ',
      ),
      throwsA(
        isA<StreamLinkException>().having(
          (StreamLinkException e) => e.code,
          'code',
          'duplicate_youtube_link',
        ),
      ),
    );

    // Resolving uploaded track streams from CloudStorageProvider (Google Drive)
    final CloudStreamSource stream = await ytLib.resolveTrackStreamSource(
      cloudType: ytTrack.cloudType,
      remoteFileId: ytTrack.remoteFileId,
      sourceType: ytTrack.sourceType,
      sourceUrl: ytTrack.sourceUrl,
    );
    expect(
      stream.streamUri.toString(),
      'https://example.com/stream/uploaded-Midnight%20Neon%20Pulse.m4a',
    );

    // Rename & delete act on Drive Vault since track is stored in Flute Music
    final Track renamedYt = await ytLib.renameTrack(
      track: ytTrack,
      newTitle: 'Midnight Custom Name',
    );
    expect(renamedYt.title, 'Midnight Custom Name');
    expect(
      fakeProvider.renamedTitles[ytTrack.remoteFileId],
      'Midnight Custom Name',
    );
    await ytLib.toggleFavorite(renamedYt.id);

    // Backup to playlists.json and restore onto a fresh Drift DB (discovering
    // both the Vault track and a regular pre-existing Drive song)
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );
    final Playlist mix = await playlistRepo.createPlaylist(name: 'YT Mix');
    await playlistRepo.addTrackToPlaylist(
      playlistId: mix.id,
      trackId: renamedYt.id,
    );
    await playlistRepo.backupPlaylistsToCloud(CloudProviderType.googleDrive);

    final AppDatabase freshDb = AppDatabase(NativeDatabase.memory());
    addTearDown(freshDb.close);
    final LibraryRepository freshLib = LibraryRepository(
      database: freshDb,
      registry: registry,
      streamLinks: StreamLinkResolverRegistry(<StreamLinkResolver>[mockYt]),
    );
    final CloudAccount freshAcc = await freshLib.connectAccount(
      CloudProviderType.googleDrive,
    );
    await freshLib.syncAccountLibrary(
      cloudAccountId: freshAcc.id,
      cloudType: CloudProviderType.googleDrive,
    );
    final PlaylistRepository freshPlaylists = PlaylistRepository(
      database: freshDb,
      registry: registry,
    );
    await freshPlaylists.restorePlaylistsFromCloud(
      cloudType: CloudProviderType.googleDrive,
      cloudAccountId: freshAcc.id,
    );
    final List<Track> restoredTracks = await freshLib.getTracksForAccount(
      freshAcc.id,
    );
    final Track restoredYt = restoredTracks.firstWhere(
      (Track t) => t.remoteFileId == 'uploaded-Midnight Neon Pulse.m4a',
    );
    expect(restoredYt.sourceType, TrackSourceTypes.cloud);
    expect(restoredYt.title, 'Midnight Custom Name');
    expect(restoredYt.isFavorite, isTrue);

    // Legacy `'youtube'` track still resolves through StreamLinkResolver cleanly
    final CloudStreamSource legacyStream = await ytLib.resolveTrackStreamSource(
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'yt:dQw4w9WgXcQ',
      sourceType: TrackSourceTypes.youtube,
      sourceUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
    );
    expect(legacyStream.streamUri.toString(), contains('audioonly'));

    // Deleting Drive Vault track deletes remote file in Drive
    await ytLib.deleteTracks(<Track>[renamedYt]);
    expect(
      fakeProvider.deletedRemoteIds,
      contains('uploaded-Midnight Neon Pulse.m4a'),
    );
  });

  test('AutoBackupScheduler backs up YouTube/playlist edits automatically, syncAccountLibrary auto-discovers existing Drive songs + auto-restores on fresh login, and clearLocalSessionCache leaves Drive intact', () async {
    final _MockYouTubeResolver mockYt = _MockYouTubeResolver();
    final StreamLinkResolverRegistry ytRegistry = StreamLinkResolverRegistry(
      <StreamLinkResolver>[mockYt],
    );

    late PlaylistRepository playlistRepo;
    final AutoBackupScheduler scheduler = AutoBackupScheduler(
      debounceDuration: const Duration(milliseconds: 20),
      backupAction: (CloudProviderType type) =>
          playlistRepo.backupPlaylistsToCloud(type),
    );
    addTearDown(scheduler.dispose);

    playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
      onPlaylistsChanged: scheduler.schedule,
    );
    final LibraryRepository autoRepo = LibraryRepository(
      database: db,
      registry: registry,
      streamLinks: ytRegistry,
      onMetadataChanged: scheduler.schedule,
    );

    final CloudAccount account = await autoRepo.connectAccount(
      CloudProviderType.googleDrive,
    );
    final Track ytTrack = await autoRepo.addYouTubeTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      rawUrl: 'https://youtu.be/dQw4w9WgXcQ',
    );
    await autoRepo.toggleFavorite(ytTrack.id);
    final Playlist pl = await playlistRepo.createPlaylist(name: 'Auto Sync');
    await playlistRepo.addTrackToPlaylist(
      playlistId: pl.id,
      trackId: ytTrack.id,
    );

    // Wait cleanly for debounced auto-backup to fire (no manual Sync Backup call).
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(
      fakeProvider.metadataFiles.containsKey(AppConfig.playlistsBackupFileName),
      isTrue,
    );

    // Reinstall simulation: Drive already holds the uploaded YT audio + another song;
    // fresh DB runs syncAccountLibrary with onAfterSyncRestore.
    fakeProvider.remoteFiles = <CloudAudioFile>[
      ...fakeProvider.remoteFiles,
      const CloudAudioFile(
        remoteFileId: 'drive-existing-2',
        cloudType: CloudProviderType.googleDrive,
        fileName: 'Preexisting Track.mp3',
        title: 'Preexisting Track',
        mimeType: 'audio/mpeg',
      ),
    ];

    final AppDatabase freshDb = AppDatabase(NativeDatabase.memory());
    addTearDown(freshDb.close);
    final PlaylistRepository freshPlaylistRepo = PlaylistRepository(
      database: freshDb,
      registry: registry,
    );
    final LibraryRepository freshRepo = LibraryRepository(
      database: freshDb,
      registry: registry,
      streamLinks: ytRegistry,
      onAfterSyncRestore:
          ({
            required CloudProviderType cloudType,
            required int cloudAccountId,
          }) async {
            await freshPlaylistRepo.restorePlaylistsFromCloud(
              cloudType: cloudType,
              cloudAccountId: cloudAccountId,
            );
          },
    );

    final CloudAccount freshAccount = await freshRepo.connectAccount(
      CloudProviderType.googleDrive,
    );
    await freshRepo.syncAccountLibrary(
      cloudAccountId: freshAccount.id,
      cloudType: CloudProviderType.googleDrive,
    );

    final List<Track> autoRestored = await freshRepo.getTracksForAccount(
      freshAccount.id,
    );
    expect(autoRestored, hasLength(2));
    final Track restoredYt = autoRestored.firstWhere(
      (Track t) => t.remoteFileId == 'uploaded-Midnight Neon Pulse.m4a',
    );
    expect(restoredYt.isFavorite, isTrue);
    expect(
      autoRestored.any((Track t) => t.remoteFileId == 'drive-existing-2'),
      isTrue,
    );
    final List<PlaylistSummary> restoredPlaylists = await freshPlaylistRepo
        .getPlaylists();
    expect(restoredPlaylists.single.playlist.name, 'Auto Sync');

    // Clear local session cache wipes Drift + YouTube RAM cache without touching Drive files.
    await freshRepo.clearLocalSessionCache();
    expect(await freshRepo.getTracksForAccount(freshAccount.id), isEmpty);
    expect(await freshPlaylistRepo.getPlaylists(), isEmpty);
    expect(mockYt.clearedCount, 1);
    expect(fakeProvider.deletedRemoteIds, isEmpty);
  });

  test('LibraryRepository online tracks: add, quality resolution, sync survival, local rename/delete, and playlists.json restore', () async {
    final _MockOnlineMusicProvider mockOnline = _MockOnlineMusicProvider();
    AudioQualityMode activeQuality = AudioQualityMode.lowData;

    final LibraryRepository onlineRepo = LibraryRepository(
      database: db,
      registry: registry,
      onlineMusic: mockOnline,
      qualityProvider: () => activeQuality,
    );
    final CloudAccount account = await onlineRepo.connectAccount(
      CloudProviderType.googleDrive,
    );

    const OnlineTrackResult candidate = OnlineTrackResult(
      providerId: 'jiosaavn',
      remoteId: 'js-900',
      title: 'Solar Breeze',
      encryptedMediaUrl: 'enc-900',
      durationMs: 204000,
      supports320kbps: true,
      artist: 'Aria Vox',
      album: 'Aurora OST',
      artworkUrl: 'https://c.saavncdn.com/900/solar-500x500.jpg',
    );

    final Track saved = await onlineRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: candidate,
    );
    expect(saved.sourceType, TrackSourceTypes.online);
    expect(saved.remoteFileId, 'online:jiosaavn:js-900');
    expect(saved.sourceUrl, 'enc-900');
    expect(saved.title, 'Solar Breeze');
    expect(saved.artist, 'Aria Vox');
    expect(saved.artworkUrl, 'https://c.saavncdn.com/900/solar-500x500.jpg');

    // Duplicate save returns existing row cleanly without creating another row
    final Track secondSave = await onlineRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: candidate,
    );
    expect(secondSave.id, saved.id);

    // Stream resolution reads active AudioQualityMode cleanly without Drive API
    final CloudStreamSource lowStream = await onlineRepo
        .resolveTrackStreamSource(
          cloudType: saved.cloudType,
          remoteFileId: saved.remoteFileId,
          sourceType: saved.sourceType,
          sourceUrl: saved.sourceUrl,
        );
    expect(
      lowStream.streamUri.toString(),
      'https://aac.saavncdn.com/enc-900_48.mp4',
    );

    activeQuality = AudioQualityMode.high;
    final CloudStreamSource highStream = await onlineRepo
        .resolveTrackStreamSource(
          cloudType: saved.cloudType,
          remoteFileId: saved.remoteFileId,
          sourceType: saved.sourceType,
          sourceUrl: saved.sourceUrl,
        );
    expect(
      highStream.streamUri.toString(),
      'https://aac.saavncdn.com/enc-900_320.mp4',
    );

    // Drive sync never prunes `'online'` tracks
    fakeProvider.remoteFiles = const <CloudAudioFile>[
      CloudAudioFile(
        remoteFileId: 'drive-song-1',
        cloudType: CloudProviderType.googleDrive,
        fileName: 'drive.mp3',
        title: 'Drive Song',
      ),
    ];
    await onlineRepo.syncAccountLibrary(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
    );
    expect(
      (await onlineRepo.getAllAccountTracks(account.id))
          .any((Track t) => t.remoteFileId == 'online:jiosaavn:js-900'),
      isTrue,
    );

    // Rename & favorite persist without touching CloudStorageProvider.renameFile
    final Track renamed = await onlineRepo.renameTrack(
      track: saved,
      newTitle: 'Solar Breeze Edit',
    );
    expect(renamed.title, 'Solar Breeze Edit');
    expect(fakeProvider.renamedTitles.containsKey(saved.remoteFileId), isFalse);
    await onlineRepo.toggleFavorite(renamed.id);

    // Backup playlists.json and restore onto fresh Drift DB
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );
    final Playlist mix = await playlistRepo.createPlaylist(name: 'Online Mix');
    await playlistRepo.addTrackToPlaylist(
      playlistId: mix.id,
      trackId: renamed.id,
    );
    await playlistRepo.backupPlaylistsToCloud(CloudProviderType.googleDrive);

    final AppDatabase freshDb = AppDatabase(NativeDatabase.memory());
    addTearDown(freshDb.close);
    final LibraryRepository freshLib = LibraryRepository(
      database: freshDb,
      registry: registry,
      onlineMusic: mockOnline,
    );
    final CloudAccount freshAcc = await freshLib.connectAccount(
      CloudProviderType.googleDrive,
    );
    final PlaylistRepository freshPlaylists = PlaylistRepository(
      database: freshDb,
      registry: registry,
    );
    await freshLib.syncAccountLibrary(
      cloudAccountId: freshAcc.id,
      cloudType: CloudProviderType.googleDrive,
    );
    await freshPlaylists.restorePlaylistsFromCloud(
      cloudType: CloudProviderType.googleDrive,
      cloudAccountId: freshAcc.id,
    );

    final List<Track> restored = await freshLib.getAllAccountTracks(
      freshAcc.id,
    );
    final Track restoredOnline = restored.firstWhere(
      (Track t) => t.remoteFileId == 'online:jiosaavn:js-900',
    );
    expect(restoredOnline.sourceType, TrackSourceTypes.online);
    expect(restoredOnline.title, 'Solar Breeze Edit');
    expect(restoredOnline.artist, 'Aria Vox');
    expect(
      restoredOnline.artworkUrl,
      'https://c.saavncdn.com/900/solar-500x500.jpg',
    );
    expect(restoredOnline.isFavorite, isTrue);
    expect(
      (await freshPlaylists.getPlaylists()).single.playlist.name,
      'Online Mix',
    );

    // Deleting `'online'` track removes locally without calling Drive deleteFile
    await onlineRepo.deleteTracks(<Track>[renamed]);
    expect(fakeProvider.deletedRemoteIds, isEmpty);
  });

  test('swapTrackStream updates online track sourceProvider and URL in-place while preserving PlaylistTracks order', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final _FakeCloudProvider fakeProvider = _FakeCloudProvider();
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[fakeProvider],
    );
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: registry,
      streamLinks: StreamLinkResolverRegistry(<StreamLinkResolver>[
        _MockYouTubeResolver(),
      ]),
      onlineMusic: _MockOnlineMusicProvider(),
    );
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );

    final CloudAccount account = await libRepo.connectAccount(
      CloudProviderType.googleDrive,
    );

    final Track t1 = await libRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-1',
        title: 'First Song',
        encryptedMediaUrl: 'enc-first',
        durationMs: 180000,
      ),
    );
    final Track t2 = await libRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-2',
        title: 'Broken Song',
        encryptedMediaUrl: 'https://www.youtube.com/watch?v=yt-2',
        durationMs: 200000,
      ),
    );
    expect(t2.sourceProvider, OnlineSourceProviders.youtube);

    final Playlist playlist = await playlistRepo.createPlaylistWithTracks(
      name: 'My Mix',
      tracks: <Track>[t1, t2],
      cloudType: CloudProviderType.googleDrive,
    );

    final Track swapped = await libRepo.swapTrackStream(
      existingTrack: t2,
      replacement: const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-replacement',
        title: 'Broken Song',
        encryptedMediaUrl: 'enc-replacement',
        durationMs: 202000,
        artworkUrl: 'https://c.saavncdn.com/rep-500x500.jpg',
      ),
    );

    expect(swapped.id, t2.id);
    expect(swapped.sourceProvider, OnlineSourceProviders.jiosaavn);
    expect(swapped.sourceUrl, 'enc-replacement');

    final PlaylistDetail? detail = await playlistRepo.getPlaylistDetail(
      playlist.id,
    );
    expect(detail?.tracks.map((Track t) => t.id), <int>[t1.id, t2.id]);
    expect(detail?.tracks.last.sourceUrl, 'enc-replacement');
  });

  test('Strict Library vs Playlist separation: online search tracks with inLibrary=false stay excluded from Library Vault while Drive & Pasted URLs appear in Vault and restore accurately', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final _FakeCloudProvider fakeProvider = _FakeCloudProvider()
      ..remoteFiles = const <CloudAudioFile>[
        CloudAudioFile(
          remoteFileId: 'drive-vault-1',
          cloudType: CloudProviderType.googleDrive,
          fileName: 'vault_drive.mp3',
          title: 'Drive Vault Song',
        ),
      ];
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[fakeProvider],
    );
    final LibraryRepository libRepo = LibraryRepository(
      database: db,
      registry: registry,
      onlineMusic: _MockOnlineMusicProvider(),
    );
    final PlaylistRepository playlistRepo = PlaylistRepository(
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

    // Online Search track added directly to a playlist -> inLibrary: false
    final Track searchTrack = await libRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'search-pl-only',
        title: 'Search Playlist Only',
        artist: 'Online Artist',
        encryptedMediaUrl: 'enc-pl-only',
        durationMs: 195000,
      ),
      inLibrary: false,
    );
    expect(searchTrack.inLibrary, isFalse);

    // Pasted direct audio URL -> inLibrary: true
    final Track pastedTrack = await libRepo.addOnlineTrack(
      cloudAccountId: account.id,
      cloudType: CloudProviderType.googleDrive,
      track: const OnlineTrackResult(
        providerId: OnlineSourceProviders.directUrl,
        remoteId: 'url_pasted_1',
        title: 'Pasted URL Track',
        encryptedMediaUrl: 'https://cdn.example.com/pasted.mp3',
        durationMs: 210000,
      ),
      inLibrary: true,
    );
    expect(pastedTrack.inLibrary, isTrue);

    await playlistRepo.createPlaylistWithTracks(
      name: 'Hybrid Mix',
      tracks: <Track>[searchTrack, pastedTrack],
      cloudType: CloudProviderType.googleDrive,
    );

    // Library Vault excludes searchTrack (`inLibrary == false`), keeps Drive + Pasted URL
    final List<Track> vault = await libRepo.getTracksForAccount(account.id);
    expect(
      vault.map((Track t) => t.title),
      containsAll(<String>['Drive Vault Song', 'Pasted URL Track']),
    );
    expect(vault.any((Track t) => t.title == 'Search Playlist Only'), isFalse);

    // Backup & restore to fresh database preserves inLibrary separation accurately
    await playlistRepo.backupPlaylistsToCloud(CloudProviderType.googleDrive);

    final AppDatabase freshDb = AppDatabase(NativeDatabase.memory());
    addTearDown(freshDb.close);
    final LibraryRepository freshLib = LibraryRepository(
      database: freshDb,
      registry: registry,
      onlineMusic: _MockOnlineMusicProvider(),
    );
    final PlaylistRepository freshPl = PlaylistRepository(
      database: freshDb,
      registry: registry,
    );
    final CloudAccount freshAcc = await freshLib.connectAccount(
      CloudProviderType.googleDrive,
    );
    await freshLib.syncAccountLibrary(
      cloudAccountId: freshAcc.id,
      cloudType: CloudProviderType.googleDrive,
      autoRestorePlaylists: false,
    );
    await freshPl.restorePlaylistsFromCloud(
      cloudType: CloudProviderType.googleDrive,
      cloudAccountId: freshAcc.id,
    );

    final List<Track> restoredVault = await freshLib.getTracksForAccount(
      freshAcc.id,
    );
    expect(
      restoredVault.any((Track t) => t.title == 'Search Playlist Only'),
      isFalse,
    );
    expect(
      restoredVault.any((Track t) => t.title == 'Pasted URL Track'),
      isTrue,
    );

    final List<PlaylistSummary> restoredPls = await freshPl.getPlaylists();
    final PlaylistDetail? detail = await freshPl.getPlaylistDetail(
      restoredPls.single.playlist.id,
    );
    expect(detail?.tracks.map((Track t) => t.title), <String>[
      'Search Playlist Only',
      'Pasted URL Track',
    ]);
  });

  test(
    'Cross-device Google login via AuthSessionController restores Drive tracks, saved online tracks, favorites, playlists, and supports manual bidirectional syncNow()',
    () async {
      final _FakeCloudProvider sharedCloud = _FakeCloudProvider()
        ..folderId = 'migrated-folder-77';
      final CloudProviderRegistry sharedRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[sharedCloud],
      );
      final _MockOnlineMusicProvider mockOnline = _MockOnlineMusicProvider();

      // Device 1: Upload Drive track, add & favorite online track, create ordered playlist.
      final AppDatabase device1Db = AppDatabase(NativeDatabase.memory());
      addTearDown(device1Db.close);
      final ProviderContainer device1Container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(device1Db),
          cloudProviderRegistryProvider.overrideWithValue(sharedRegistry),
          onlineMusicProvider.overrideWithValue(mockOnline),
          streamLinkResolverRegistryProvider.overrideWithValue(
            StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
          ),
        ],
      );
      addTearDown(device1Container.dispose);

      await device1Container
          .read(authSessionProvider.notifier)
          .connectGoogleDrive();
      final CloudAccount? dev1Account =
          device1Container.read(authSessionProvider).value;
      expect(dev1Account, isNotNull);

      final LibraryRepository dev1Lib = device1Container.read(
        libraryRepositoryProvider,
      );
      final PlaylistRepository dev1Playlists = device1Container.read(
        playlistRepositoryProvider,
      );

      final List<Track> uploaded = await dev1Lib.uploadAudioFiles(
        cloudAccountId: dev1Account!.id,
        cloudType: CloudProviderType.googleDrive,
        requests: const <CloudUploadRequest>[
          CloudUploadRequest(
            sourceFilePath: 'dummy/cloud.mp3',
            fileName: 'cloud.mp3',
            title: 'Cloud Anthem',
            artist: 'Skyline',
          ),
        ],
      );
      final Track onlineSaved = await dev1Lib.addOnlineTrack(
        cloudAccountId: dev1Account.id,
        cloudType: CloudProviderType.googleDrive,
        track: const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-501',
          title: 'Neon Drift',
          artist: 'Luna',
          encryptedMediaUrl: 'enc-501',
          durationMs: 185000,
          artworkUrl: 'https://c.saavncdn.com/501/neon.jpg',
        ),
      );
      await dev1Lib.toggleFavorite(onlineSaved.id);
      await dev1Lib.toggleFavorite(uploaded.single.id);

      final Playlist roadtrip = await dev1Playlists.createPlaylistWithTracks(
        name: 'Cross Device Mix',
        tracks: <Track>[onlineSaved, uploaded.single],
        cloudType: CloudProviderType.googleDrive,
      );
      expect(roadtrip.name, 'Cross Device Mix');

      // Flush debounced auto-backup (simulating background write completing).
      await device1Container.read(autoBackupSchedulerProvider).flush();
      expect(
        sharedCloud.metadataFiles.containsKey(
          AppConfig.playlistsBackupFileName,
        ),
        isTrue,
      );

      // Device 2: Brand-new phone signs into the same Google account.
      final AppDatabase device2Db = AppDatabase(NativeDatabase.memory());
      addTearDown(device2Db.close);
      final ProviderContainer device2Container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(device2Db),
          cloudProviderRegistryProvider.overrideWithValue(sharedRegistry),
          onlineMusicProvider.overrideWithValue(mockOnline),
          streamLinkResolverRegistryProvider.overrideWithValue(
            StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
          ),
        ],
      );
      addTearDown(device2Container.dispose);

      await device2Container
          .read(authSessionProvider.notifier)
          .connectGoogleDrive();
      final CloudAccount? dev2Account =
          device2Container.read(authSessionProvider).value;
      expect(dev2Account, isNotNull);
      expect(dev2Account!.rootFolderId, 'migrated-folder-77');

      final LibraryRepository dev2Lib = device2Container.read(
        libraryRepositoryProvider,
      );
      final PlaylistRepository dev2Playlists = device2Container.read(
        playlistRepositoryProvider,
      );

      final List<Track> dev2AllTracks = await dev2Lib.getAllAccountTracks(
        dev2Account.id,
      );
      expect(dev2AllTracks, hasLength(2));
      final Track restoredCloud = dev2AllTracks.firstWhere(
        (Track t) => t.remoteFileId == 'uploaded-cloud.mp3',
      );
      final Track restoredOnline = dev2AllTracks.firstWhere(
        (Track t) => t.remoteFileId == 'online:jiosaavn:js-501',
      );
      expect(restoredCloud.isFavorite, isTrue);
      expect(restoredOnline.isFavorite, isTrue);
      expect(restoredOnline.inLibrary, isFalse);

      final List<PlaylistSummary> dev2Lists = await dev2Playlists.getPlaylists();
      expect(dev2Lists.single.playlist.name, 'Cross Device Mix');
      final PlaylistDetail? dev2Detail = await dev2Playlists.getPlaylistDetail(
        dev2Lists.single.playlist.id,
      );
      expect(
        dev2Detail?.tracks.map((Track t) => t.remoteFileId).toList(),
        <String>['online:jiosaavn:js-501', 'uploaded-cloud.mp3'],
      );

      // Device 2 creates a new playlist locally and invokes manual syncNow():
      // bidirectional sync merges and pushes updated playlists.json to Drive.
      await dev2Playlists.createPlaylist(name: 'Phone Two Additions');
      final LibrarySyncResult manualResult = await device2Container
          .read(authSessionProvider.notifier)
          .syncNow();
      expect(manualResult.totalRemoteCount, 1);
      expect(
        sharedCloud.metadataFiles[AppConfig.playlistsBackupFileName],
        contains('Phone Two Additions'),
      );
    },
  );

  test(
    'restorePlaylistsFromCloud falls back to airloop_backup.json and upgrades to playlists.json',
    () async {
      final _FakeCloudProvider legacyCloud = _FakeCloudProvider()
        ..remoteFiles = const <CloudAudioFile>[
          CloudAudioFile(
            remoteFileId: 'airloop-track-1',
            cloudType: CloudProviderType.googleDrive,
            fileName: 'legacy.mp3',
            title: 'Legacy Song',
          ),
        ]
        ..metadataFiles['airloop_backup.json'] =
            '{"schemaVersion":5,"playlists":[{"name":"Old AirLoop List","tracks":[{"cloudType":"google_drive","remoteFileId":"airloop-track-1","sourceType":"cloud","sortOrder":0}]}],"favorites":[{"cloudType":"google_drive","remoteFileId":"airloop-track-1"}],"trackMetadata":[{"cloudType":"google_drive","remoteFileId":"airloop-track-1","sourceType":"cloud","isFavorite":true}]}';
      final CloudProviderRegistry legacyRegistry = CloudProviderRegistry(
        <CloudStorageProvider>[legacyCloud],
      );
      final PlaylistRepository playlistRepo = PlaylistRepository(
        database: db,
        registry: legacyRegistry,
      );
      final LibraryRepository libRepo = LibraryRepository(
        database: db,
        registry: legacyRegistry,
        onAfterSyncRestore:
            ({
              required CloudProviderType cloudType,
              required int cloudAccountId,
            }) async {
              await playlistRepo.restorePlaylistsFromCloud(
                cloudType: cloudType,
                cloudAccountId: cloudAccountId,
              );
            },
      );

      final CloudAccount account = await libRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      await libRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: CloudProviderType.googleDrive,
      );

      final List<Track> tracks = await libRepo.getTracksForAccount(account.id);
      expect(tracks.single.isFavorite, isTrue);
      final List<PlaylistSummary> playlists = await playlistRepo.getPlaylists();
      expect(playlists.single.playlist.name, 'Old AirLoop List');
      expect(
        legacyCloud.metadataFiles.containsKey(AppConfig.playlistsBackupFileName),
        isTrue,
      );
    },
  );
}

class _MockOnlineMusicProvider implements OnlineMusicProvider {
  @override
  String get providerId => 'jiosaavn';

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
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  void clearCache() {}

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final String kbps = switch (quality) {
      AudioQualityMode.lowData => '48',
      AudioQualityMode.balanced => '96',
      AudioQualityMode.high => '320',
    };
    return Uri.parse('https://aac.saavncdn.com/${encryptedMediaUrl}_$kbps.mp4');
  }
}

class _MockYouTubeResolver implements StreamLinkResolver {
  int clearedCount = 0;
  final List<int> audioPayload = List<int>.generate(256, (int i) => i % 256);

  @override
  String get sourceType => TrackSourceTypes.youtube;

  @override
  void clearCache() {
    clearedCount += 1;
  }

  @override
  bool canHandle(Uri uri) =>
      uri.host.contains('youtu.be') || uri.host.contains('youtube.com');

  @override
  Future<StreamLinkMetadata> fetchMetadata(Uri uri) async {
    return const StreamLinkMetadata(
      sourceType: TrackSourceTypes.youtube,
      canonicalUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      remoteId: 'yt:dQw4w9WgXcQ',
      title: 'Midnight Neon Pulse',
      durationMs: 195000,
      mimeType: 'audio/mp4',
    );
  }

  @override
  Future<ResolvedAudioStream> resolveAudioStream(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async {
    return ResolvedAudioStream(
      streamUri: Uri.parse(
        'https://rr2---sn.googlevideo.com/videoplayback?mime=audioonly',
      ),
      contentLength: audioPayload.length,
      contentType: 'audio/mp4',
      byteStreamFactory: (int start, int end) {
        final int clampedEnd = end.clamp(start, audioPayload.length);
        return Stream<List<int>>.value(audioPayload.sublist(start, clampedEnd));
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
