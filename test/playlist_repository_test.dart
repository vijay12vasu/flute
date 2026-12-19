import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';

class _MemoryCloudProvider implements CloudStorageProvider {
  final Map<String, String> metadataFiles = <String, String>{};
  List<CloudAudioFile> remoteFiles = <CloudAudioFile>[];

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
      const CloudStorageQuota(usedBytes: 0, limitBytes: 100);

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<String> ensureRootFolder() async => 'folder-1';

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    return CloudStreamSource(
      streamUri: Uri.parse('https://example.com/$remoteFileId'),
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
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-1',
      email: 'listener@example.com',
      displayName: 'Listener',
      rootFolderId: 'folder-1',
    );
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    throw UnimplementedError();
  }
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  test(
    'PlaylistRepository supports CRUD, reordering, backup, and restore',
    () async {
      final _MemoryCloudProvider cloud = _MemoryCloudProvider()
        ..remoteFiles = const <CloudAudioFile>[
          CloudAudioFile(
            remoteFileId: 'drive-1',
            cloudType: CloudProviderType.googleDrive,
            fileName: 'alpha.mp3',
            title: 'Alpha',
            artist: 'Artist A',
          ),
          CloudAudioFile(
            remoteFileId: 'drive-2',
            cloudType: CloudProviderType.googleDrive,
            fileName: 'beta.mp3',
            title: 'Beta',
            artist: 'Artist B',
          ),
          CloudAudioFile(
            remoteFileId: 'drive-3',
            cloudType: CloudProviderType.googleDrive,
            fileName: 'gamma.mp3',
            title: 'Gamma',
            artist: 'Artist C',
          ),
        ];

      final CloudProviderRegistry registry = CloudProviderRegistry(
        <CloudStorageProvider>[cloud],
      );
      final AppDatabase db1 = AppDatabase(NativeDatabase.memory());
      addTearDown(db1.close);

      final LibraryRepository lib1 = LibraryRepository(
        database: db1,
        registry: registry,
      );
      final PlaylistRepository repo1 = PlaylistRepository(
        database: db1,
        registry: registry,
      );

      final CloudAccount account1 = await lib1.connectAccount(
        CloudProviderType.googleDrive,
      );
      await lib1.syncAccountLibrary(
        cloudAccountId: account1.id,
        cloudType: CloudProviderType.googleDrive,
      );
      final List<Track> tracks = await lib1.getTracksForAccount(account1.id);

      // Create & rename
      final Playlist created = await repo1.createPlaylist(name: 'Late Night');
      await repo1.renamePlaylist(playlistId: created.id, name: 'Aurora Mix');

      // Add & reorder tracks: [Alpha, Beta, Gamma] -> move Gamma to index 0
      await repo1.addTrackToPlaylist(
        playlistId: created.id,
        trackId: tracks[0].id,
      );
      await repo1.addTrackToPlaylist(
        playlistId: created.id,
        trackId: tracks[1].id,
      );
      await repo1.addTrackToPlaylist(
        playlistId: created.id,
        trackId: tracks[2].id,
      );
      await repo1.reorderPlaylistTracks(
        playlistId: created.id,
        oldIndex: 2,
        newIndex: 0,
      );

      PlaylistDetail? detail1 = await repo1.getPlaylistDetail(created.id);
      expect(detail1?.playlist.name, 'Aurora Mix');
      expect(
        detail1?.tracks.map((Track t) => t.remoteFileId).toList(),
        <String>['drive-3', 'drive-1', 'drive-2'],
      );

      // Favorite & play stats on track 1 before backup
      await lib1.toggleFavorite(tracks[0].id);
      await lib1.recordTrackPlayed(tracks[0].id);

      // Backup playlists.json to cloud
      await repo1.backupPlaylistsToCloud(CloudProviderType.googleDrive);
      expect(
        cloud.metadataFiles.containsKey(AppConfig.playlistsBackupFileName),
        isTrue,
      );

      // Remove Beta locally and test restore on a brand-new phone database
      await repo1.removeTrackFromPlaylist(
        playlistId: created.id,
        trackId: tracks[1].id,
      );
      detail1 = await repo1.getPlaylistDetail(created.id);
      expect(
        detail1?.tracks.map((Track t) => t.remoteFileId).toList(),
        <String>['drive-3', 'drive-1'],
      );

      // Delete playlist test
      final Playlist temp = await repo1.createPlaylist(name: 'Temp');
      await repo1.deletePlaylist(temp.id);
      expect((await repo1.getPlaylists()).length, 1);

      // Fresh phone DB restores playlists.json cleanly
      final AppDatabase db2 = AppDatabase(NativeDatabase.memory());
      addTearDown(db2.close);
      final LibraryRepository lib2 = LibraryRepository(
        database: db2,
        registry: registry,
      );
      final PlaylistRepository repo2 = PlaylistRepository(
        database: db2,
        registry: registry,
      );

      final CloudAccount account2 = await lib2.connectAccount(
        CloudProviderType.googleDrive,
      );
      await lib2.syncAccountLibrary(
        cloudAccountId: account2.id,
        cloudType: CloudProviderType.googleDrive,
      );

      final PlaylistRestoreResult restored = await repo2
          .restorePlaylistsFromCloud(
            cloudType: CloudProviderType.googleDrive,
            cloudAccountId: account2.id,
          );
      expect(restored.playlistsRestored, 1);
      expect(restored.tracksLinked, 3);
      expect(restored.skippedMissingTracks, 0);

      final List<PlaylistSummary> restoredLists = await repo2.getPlaylists();
      expect(restoredLists.single.playlist.name, 'Aurora Mix');
      final PlaylistDetail? restoredDetail = await repo2.getPlaylistDetail(
        restoredLists.single.playlist.id,
      );
      expect(
        restoredDetail?.tracks.map((Track t) => t.remoteFileId).toList(),
        <String>['drive-3', 'drive-1', 'drive-2'],
      );

      final List<Track> restoredFavs = await lib2
          .watchFavoriteTracks(account2.id)
          .first;
      expect(restoredFavs.map((Track t) => t.remoteFileId), <String>[
        'drive-1',
      ]);
      final List<Track> restoredMost = await lib2
          .watchMostPlayedTracks(account2.id)
          .first;
      expect(restoredMost.single.playCount, 1);
    },
  );
}
