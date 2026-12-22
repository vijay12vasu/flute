import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../../core/config/app_config.dart';
import '../cloud_models.dart';
import '../cloud_storage_provider.dart';
import 'google_drive_audio_formats.dart';
import 'google_drive_auth_client.dart';

/// Factory for creating a [drive.DriveApi] from an authenticated [http.Client].
typedef DriveApiFactory = drive.DriveApi Function(http.Client client);

/// Locked Google Drive implementation of [CloudStorageProvider].
///
/// Enforces:
/// - Narrow `drive.file` OAuth scope only.
/// - Single dedicated folder (`AppConfig.cloudFolderName`) marked with
///   `appProperties: {flute_root: true}`.
/// - Parent-folder verification on listing, uploading, deleting, and streaming.
class GoogleDriveStorageProvider implements CloudStorageProvider {
  /// Creates a [GoogleDriveStorageProvider].
  GoogleDriveStorageProvider({
    required this._sessionSource,
    DriveApiFactory? driveApiFactory,
    this._resumableChunkSizeBytes = 256 * 1024,
  }) : _driveApiFactory = driveApiFactory ?? drive.DriveApi.new;

  static const String _folderMimeType = 'application/vnd.google-apps.folder';
  static const String _legacyCloudFolderName = 'AirLoop Music';
  static const String _legacyRootFolderAppPropertyKey = 'airloop_root';
  static const String _legacyBackupFileName = 'airloop_backup.json';
  static const String _fileListFields =
      'nextPageToken, files(id, name, mimeType, size, parents, trashed, appProperties)';
  static const String _singleFileFields =
      'id, name, mimeType, size, parents, trashed, appProperties';
  static const int _pageSize = 100;

  final GoogleDriveSessionSource _sessionSource;
  final DriveApiFactory _driveApiFactory;
  final int _resumableChunkSizeBytes;

  String? _cachedRootFolderId;

  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<CloudAccountProfile> signIn() async {
    _cachedRootFolderId = null;
    final CloudAccountProfile profile = await _sessionSource.signIn();
    final String folderId = await ensureRootFolder();
    return profile.copyWith(rootFolderId: folderId);
  }

  @override
  Future<void> signOut() async {
    _cachedRootFolderId = null;
    await _sessionSource.signOut();
  }

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async {
    final CloudAccountProfile? profile = await _sessionSource.restoreSession();
    if (profile == null) {
      return null;
    }
    if (profile.rootFolderId != null && profile.rootFolderId!.isNotEmpty) {
      return profile;
    }
    final String? cachedId = await _sessionSource.getCachedRootFolderId();
    if (cachedId != null && cachedId.isNotEmpty) {
      return profile.copyWith(rootFolderId: cachedId);
    }
    return profile;
  }

  @override
  Future<String> ensureRootFolder() async {
    final String? inMemoryId = _cachedRootFolderId;
    if (inMemoryId != null && inMemoryId.isNotEmpty) {
      return inMemoryId;
    }

    return _withDriveApi((drive.DriveApi api) async {
      // 1. Primary lookup: tagged with flute_root=true OR legacy AirLoop folder
      final String escapedKey = _escapeQueryValue(
        AppConfig.rootFolderAppPropertyKey,
      );
      final String escapedValue = _escapeQueryValue(
        AppConfig.rootFolderAppPropertyValue,
      );
      final String escapedLegacyKey = _escapeQueryValue(
        _legacyRootFolderAppPropertyKey,
      );
      final String escapedLegacyFolderName = _escapeQueryValue(
        _legacyCloudFolderName,
      );
      final String taggedQuery =
          "mimeType = '$_folderMimeType' "
          'and trashed = false '
          "and (appProperties has { key='$escapedKey' and value='$escapedValue' } "
          "or appProperties has { key='$escapedLegacyKey' and value='$escapedValue' } "
          "or name = '$escapedLegacyFolderName')";

      final drive.FileList taggedList = await api.files.list(
        q: taggedQuery,
        spaces: 'drive',
        pageSize: 20,
        $fields: 'files(id, name, trashed, appProperties)',
      );

      final List<drive.File> candidates = (taggedList.files ?? <drive.File>[])
          .where(
            (drive.File f) =>
                f.id != null && f.id!.isNotEmpty && f.trashed != true,
          )
          .toList(growable: false);

      if (candidates.isNotEmpty) {
        final List<drive.File> fluteFolders = <drive.File>[];
        final List<drive.File> legacyFolders = <drive.File>[];

        for (final drive.File candidate in candidates) {
          final bool hasFluteProp =
              candidate.appProperties?[AppConfig.rootFolderAppPropertyKey] ==
              AppConfig.rootFolderAppPropertyValue;
          final bool hasLegacyProp =
              candidate.appProperties?[_legacyRootFolderAppPropertyKey] ==
              AppConfig.rootFolderAppPropertyValue;
          final bool isNamedLegacy = candidate.name == _legacyCloudFolderName;
          final bool needsLegacyAdoption =
              isNamedLegacy || (hasLegacyProp && !hasFluteProp);
          if (needsLegacyAdoption) {
            legacyFolders.add(candidate);
          } else {
            fluteFolders.add(candidate);
          }
        }

        if (fluteFolders.length == 1 && legacyFolders.isEmpty) {
          final String id = fluteFolders.single.id!;
          _cachedRootFolderId = id;
          await _sessionSource.cacheRootFolderId(id);
          return id;
        }

        if (fluteFolders.isEmpty && legacyFolders.isNotEmpty) {
          final drive.File chosen = await _pickBestLegacyFolder(
            api,
            legacyFolders,
          );
          final String adoptedId = await _adoptLegacyFolder(api, chosen);
          _cachedRootFolderId = adoptedId;
          await _sessionSource.cacheRootFolderId(adoptedId);
          return adoptedId;
        }

        if (fluteFolders.isNotEmpty && legacyFolders.isNotEmpty) {
          final drive.File? populatedFlute = await _findPopulatedFolder(
            api,
            fluteFolders,
          );
          final drive.File? populatedLegacy = await _findPopulatedFolder(
            api,
            legacyFolders,
          );

          if (populatedFlute == null && populatedLegacy != null) {
            final String adoptedId = await _adoptLegacyFolder(
              api,
              populatedLegacy,
            );
            await _trashDuplicateFolders(api, fluteFolders);
            _cachedRootFolderId = adoptedId;
            await _sessionSource.cacheRootFolderId(adoptedId);
            return adoptedId;
          }

          final String chosenId = (populatedFlute ?? fluteFolders.first).id!;
          _cachedRootFolderId = chosenId;
          await _sessionSource.cacheRootFolderId(chosenId);
          return chosenId;
        }

        if (fluteFolders.length > 1) {
          final drive.File chosen =
              await _findPopulatedFolder(api, fluteFolders) ??
              fluteFolders.first;
          final String chosenId = chosen.id!;
          _cachedRootFolderId = chosenId;
          await _sessionSource.cacheRootFolderId(chosenId);
          return chosenId;
        }
      }

      // 2. Fresh-install fallback: locate an existing non-trashed folder named
      //    "Flute Music" before creating a new one, and patch flute_root=true.
      final String escapedFolderName = _escapeQueryValue(
        AppConfig.cloudFolderName,
      );
      final String namedQuery =
          "mimeType = '$_folderMimeType' "
          'and trashed = false '
          "and name = '$escapedFolderName'";

      final drive.FileList namedList = await api.files.list(
        q: namedQuery,
        spaces: 'drive',
        pageSize: 10,
        $fields: 'files(id, name, trashed, appProperties)',
      );

      for (final drive.File candidate in (namedList.files ?? <drive.File>[])) {
        final String? id = candidate.id;
        if (id != null && id.isNotEmpty && candidate.trashed != true) {
          try {
            final Map<String, String> nextProps = <String, String>{
              for (final MapEntry<String, String?> entry
                  in (candidate.appProperties ?? const <String, String?>{})
                      .entries)
                if (entry.value != null) entry.key: entry.value!,
              AppConfig.rootFolderAppPropertyKey:
                  AppConfig.rootFolderAppPropertyValue,
            };
            await api.files.update(
              drive.File()..appProperties = nextProps,
              id,
              $fields: 'id',
            );
          } catch (_) {
            // Folder reuse still succeeds even if property patch fails.
          }
          _cachedRootFolderId = id;
          await _sessionSource.cacheRootFolderId(id);
          return id;
        }
      }

      final drive.File folderMetadata = drive.File()
        ..name = AppConfig.cloudFolderName
        ..mimeType = _folderMimeType
        ..appProperties = <String, String>{
          AppConfig.rootFolderAppPropertyKey:
              AppConfig.rootFolderAppPropertyValue,
        };

      final drive.File created = await api.files.create(
        folderMetadata,
        $fields: 'id, name, mimeType, appProperties',
      );

      final String? createdId = created.id;
      if (createdId == null || createdId.isEmpty) {
        throw const CloudStorageException(
          'Google Drive created the root folder without returning an ID.',
          code: 'root_folder_create_failed',
        );
      }

      _cachedRootFolderId = createdId;
      await _sessionSource.cacheRootFolderId(createdId);
      return createdId;
    });
  }

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async {
    final String folderId = await ensureRootFolder();

    return _withDriveApi((drive.DriveApi api) async {
      final String escapedFolderId = _escapeQueryValue(folderId);
      final String query =
          "'$escapedFolderId' in parents "
          'and trashed = false '
          "and (mimeType contains 'audio/' "
          "or mimeType = 'video/webm' "
          "or mimeType = 'application/ogg' "
          "or mimeType = 'application/octet-stream')";

      final List<CloudAudioFile> results = <CloudAudioFile>[];
      String? pageToken;

      do {
        final drive.FileList page = await api.files.list(
          q: query,
          spaces: 'drive',
          pageSize: _pageSize,
          pageToken: pageToken,
          $fields: _fileListFields,
        );

        final List<drive.File> files = page.files ?? <drive.File>[];
        for (final drive.File file in files) {
          if (!_isValidChildAudioFile(file, lockedFolderId: folderId)) {
            continue;
          }
          results.add(_mapDriveFileToAudioFile(file));
        }

        final String? nextToken = page.nextPageToken;
        pageToken = (nextToken != null && nextToken.isNotEmpty)
            ? nextToken
            : null;
      } while (pageToken != null);

      return List<CloudAudioFile>.unmodifiable(results);
    });
  }

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async {
    if (remoteFileId.trim().isEmpty) {
      throw const CloudStorageException(
        'Remote file ID must not be empty.',
        code: 'invalid_file_id',
      );
    }

    final String folderId = await ensureRootFolder();

    await _withDriveApi((drive.DriveApi api) async {
      final Object response = await api.files.get(
        remoteFileId,
        $fields: 'id, name, mimeType, parents, trashed',
      );
      if (response is! drive.File) {
        throw const CloudStorageException(
          'Unexpected response type while verifying Google Drive file metadata.',
          code: 'invalid_metadata_response',
        );
      }
      _assertFileInsideLockedFolder(
        response,
        remoteFileId: remoteFileId,
        lockedFolderId: folderId,
      );
    });

    final String accessToken = await _sessionSource.getAccessToken();
    final Uri streamUri = Uri.parse(
      'https://www.googleapis.com/drive/v3/files/${Uri.encodeComponent(remoteFileId)}?alt=media',
    );

    return CloudStreamSource(
      streamUri: streamUri,
      headers: <String, String>{'Authorization': 'Bearer $accessToken'},
    );
  }

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async {
    final String mimeType = GoogleDriveAudioFormats.resolveMimeType(
      fileName: request.fileName,
      explicitMimeType: request.mimeType,
    );

    final Stream<List<int>> Function()? streamFactory = request.streamFactory;
    late final int totalBytes;
    late final Stream<List<int>> rawByteStream;

    if (streamFactory != null) {
      final int? declaredBytes = request.fileSizeBytes;
      if (declaredBytes == null || declaredBytes <= 0) {
        throw CloudStorageException(
          'Cannot stream-upload without a valid positive byte length: ${request.fileName}',
          code: 'empty_source_file',
        );
      }
      totalBytes = declaredBytes;
      rawByteStream = streamFactory();
    } else {
      final io.File sourceFile = io.File(request.sourceFilePath);
      if (!await sourceFile.exists()) {
        throw CloudStorageException(
          'Upload source file does not exist: ${request.sourceFilePath}',
          code: 'source_file_not_found',
        );
      }

      totalBytes = await sourceFile.length();
      if (totalBytes <= 0) {
        throw CloudStorageException(
          'Cannot upload an empty audio file: ${request.fileName}',
          code: 'empty_source_file',
        );
      }
      rawByteStream = sourceFile.openRead();
    }

    final String folderId = await ensureRootFolder();

    final String? ytVideoId = _extractYouTubeVideoId(request.externalSourceUrl);
    final Map<String, String> appProps = <String, String>{
      if (request.title != null && request.title!.trim().isNotEmpty)
        'flute_title': request.title!.trim(),
      if (request.artist != null && request.artist!.trim().isNotEmpty)
        'flute_artist': request.artist!.trim(),
      if (request.album != null && request.album!.trim().isNotEmpty)
        'flute_album': request.album!.trim(),
      if (request.durationMs != null)
        'flute_duration_ms': '${request.durationMs}',
      'flute_yt_id': ?ytVideoId,
    };

    final drive.File metadata = drive.File()
      ..name = request.fileName
      ..mimeType = mimeType
      ..parents = <String>[folderId]
      ..appProperties = appProps.isEmpty ? null : appProps;

    int bytesSent = 0;
    final Stream<List<int>> trackedStream = rawByteStream.map((
      List<int> chunk,
    ) {
      bytesSent += chunk.length;
      onProgress?.call(bytesSent, totalBytes);
      return chunk;
    });

    final drive.Media uploadMedia = drive.Media(
      trackedStream,
      totalBytes,
      contentType: mimeType,
    );

    return _withDriveApi((drive.DriveApi api) async {
      final drive.File created = await api.files.create(
        metadata,
        $fields: _singleFileFields,
        uploadOptions: drive.ResumableUploadOptions(
          chunkSize: _resumableChunkSizeBytes,
        ),
        uploadMedia: uploadMedia,
      );

      if (created.id == null || created.id!.isEmpty) {
        throw const CloudStorageException(
          'Google Drive upload succeeded without returning a file ID.',
          code: 'upload_missing_file_id',
        );
      }

      final CloudAudioFile mapped = _mapDriveFileToAudioFile(created);
      return CloudAudioFile(
        remoteFileId: mapped.remoteFileId,
        cloudType: mapped.cloudType,
        fileName: mapped.fileName,
        title: request.title?.trim().isNotEmpty == true
            ? request.title!.trim()
            : mapped.title,
        artist: request.artist ?? mapped.artist,
        album: request.album ?? mapped.album,
        durationMs: request.durationMs ?? mapped.durationMs,
        mimeType: mapped.mimeType ?? mimeType,
        fileSizeBytes: mapped.fileSizeBytes ?? totalBytes,
        sourceUrl: request.externalSourceUrl ?? mapped.sourceUrl,
      );
    });
  }

  @override
  Future<void> deleteFile(String remoteFileId) async {
    if (remoteFileId.trim().isEmpty) {
      throw const CloudStorageException(
        'Remote file ID must not be empty.',
        code: 'invalid_file_id',
      );
    }

    final String folderId = await ensureRootFolder();

    await _withDriveApi((drive.DriveApi api) async {
      final Object response = await api.files.get(
        remoteFileId,
        $fields: 'id, name, parents, trashed',
      );
      if (response is! drive.File) {
        throw const CloudStorageException(
          'Unexpected response type while verifying file before deletion.',
          code: 'invalid_metadata_response',
        );
      }

      _assertFileInsideLockedFolder(
        response,
        remoteFileId: remoteFileId,
        lockedFolderId: folderId,
      );

      await api.files.delete(remoteFileId);
    });
  }

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async {
    final String trimmed = newTitle.trim();
    if (remoteFileId.trim().isEmpty || trimmed.isEmpty) {
      throw const CloudStorageException(
        'File ID and new title must not be empty.',
        code: 'invalid_rename_args',
      );
    }

    final String folderId = await ensureRootFolder();

    return _withDriveApi((drive.DriveApi api) async {
      final Object response = await api.files.get(
        remoteFileId,
        $fields: _singleFileFields,
      );
      if (response is! drive.File) {
        throw const CloudStorageException(
          'Unexpected response type while verifying file before renaming.',
          code: 'invalid_metadata_response',
        );
      }

      _assertFileInsideLockedFolder(
        response,
        remoteFileId: remoteFileId,
        lockedFolderId: folderId,
      );

      final Map<String, String> nextProps = <String, String>{
        for (final MapEntry<String, String?> entry
            in (response.appProperties ?? const <String, String?>{}).entries)
          if (entry.value != null) entry.key: entry.value!,
        'flute_title': trimmed,
      };

      final drive.File updateMeta = drive.File()..appProperties = nextProps;
      final drive.File updated = await api.files.update(
        updateMeta,
        remoteFileId,
        $fields: _singleFileFields,
      );
      return _mapDriveFileToAudioFile(updated);
    });
  }

  @override
  Future<CloudStorageQuota> getStorageQuota() async {
    return _withDriveApi((drive.DriveApi api) async {
      final drive.About about = await api.about.get(
        $fields: 'storageQuota(limit,usage,usageInDrive)',
      );
      final drive.AboutStorageQuota? quota = about.storageQuota;
      return CloudStorageQuota(
        usedBytes: int.tryParse(quota?.usage ?? '') ?? 0,
        limitBytes: int.tryParse(quota?.limit ?? ''),
        driveUsedBytes: int.tryParse(quota?.usageInDrive ?? ''),
      );
    });
  }

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {
    final String folderId = await ensureRootFolder();
    final List<int> bytes = utf8.encode(jsonContent);

    await _withDriveApi((drive.DriveApi api) async {
      final drive.File? existing = await _findLockedFolderFileByName(
        api,
        folderId: folderId,
        fileName: fileName,
      );

      final drive.Media media = drive.Media(
        Stream<List<int>>.value(bytes),
        bytes.length,
        contentType: 'application/json',
      );

      if (existing != null && existing.id != null) {
        final drive.File updateMeta = drive.File()
          ..name = fileName
          ..mimeType = 'application/json';
        await api.files.update(
          updateMeta,
          existing.id!,
          uploadMedia: media,
          $fields: 'id, name, parents',
        );
        return;
      }

      final drive.File createMeta = drive.File()
        ..name = fileName
        ..mimeType = 'application/json'
        ..parents = <String>[folderId];
      await api.files.create(
        createMeta,
        uploadMedia: media,
        $fields: 'id, name, parents',
      );
    });
  }

  @override
  Future<String?> loadMetadataFile({required String fileName}) async {
    final String folderId = await ensureRootFolder();
    final List<String> fallbackNames =
        fileName == AppConfig.playlistsBackupFileName
        ? const <String>[AppConfig.guestBackupFileName, _legacyBackupFileName]
        : (fileName == AppConfig.guestBackupFileName
              ? const <String>[_legacyBackupFileName]
              : const <String>[]);

    return _withDriveApi((drive.DriveApi api) async {
      final drive.File? existing = await _findLockedFolderFileByName(
        api,
        folderId: folderId,
        fileName: fileName,
        fallbackNames: fallbackNames,
      );
      if (existing == null || existing.id == null) {
        return null;
      }

      _assertFileInsideLockedFolder(
        existing,
        remoteFileId: existing.id!,
        lockedFolderId: folderId,
      );

      final Object mediaResponse = await api.files.get(
        existing.id!,
        downloadOptions: drive.DownloadOptions.fullMedia,
      );
      if (mediaResponse is! drive.Media) {
        throw const CloudStorageException(
          'Unexpected response while reading metadata file from Google Drive.',
          code: 'invalid_metadata_download',
        );
      }
      return utf8.decodeStream(mediaResponse.stream);
    });
  }

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async {
    if (remoteFileId.trim().isEmpty) {
      throw const CloudStorageException(
        'Remote file ID must not be empty.',
        code: 'invalid_file_id',
      );
    }
    final int clampedMaxBytes = maxBytes.clamp(1, 65536);
    final String folderId = await ensureRootFolder();

    await _withDriveApi((drive.DriveApi api) async {
      final Object response = await api.files.get(
        remoteFileId,
        $fields: 'id, name, parents, trashed',
      );
      if (response is! drive.File) {
        throw const CloudStorageException(
          'Unexpected response type while verifying file for header read.',
          code: 'invalid_metadata_response',
        );
      }
      _assertFileInsideLockedFolder(
        response,
        remoteFileId: remoteFileId,
        lockedFolderId: folderId,
      );
    });

    final http.Client client = await _sessionSource
        .createAuthenticatedHttpClient();
    try {
      final Uri uri = Uri.parse(
        'https://www.googleapis.com/drive/v3/files/${Uri.encodeComponent(remoteFileId)}?alt=media',
      );
      final http.Response response = await client.get(
        uri,
        headers: <String, String>{'Range': 'bytes=0-${clampedMaxBytes - 1}'},
      );

      if (response.statusCode == 200 || response.statusCode == 206) {
        final Uint8List bytes = response.bodyBytes;
        return bytes.length > clampedMaxBytes
            ? Uint8List.sublistView(bytes, 0, clampedMaxBytes)
            : bytes;
      }

      if (response.statusCode == 404) {
        throw CloudStorageException(
          'Remote file "$remoteFileId" was not found.',
          code: 'gdrive_api_404',
        );
      }
      if (response.statusCode == 429 || response.statusCode == 503) {
        throw CloudStorageException(
          'Google Drive rate limited (${response.statusCode}).',
          code: 'gdrive_api_${response.statusCode}',
        );
      }
      throw CloudStorageException(
        'Failed to fetch header bytes (HTTP ${response.statusCode}).',
        code: 'gdrive_api_${response.statusCode}',
      );
    } finally {
      client.close();
    }
  }

  Future<drive.File?> _findLockedFolderFileByName(
    drive.DriveApi api, {
    required String folderId,
    required String fileName,
    List<String> fallbackNames = const <String>[],
  }) async {
    final String escapedFolderId = _escapeQueryValue(folderId);
    final List<String> searchNames = <String>[
      fileName,
      for (final String name in fallbackNames)
        if (name != fileName) name,
    ];
    final String nameClause = searchNames.length == 1
        ? "name = '${_escapeQueryValue(searchNames.single)}'"
        : '(${searchNames.map((String n) => "name = '${_escapeQueryValue(n)}'").join(' or ')})';
    final String query =
        "'$escapedFolderId' in parents "
        'and $nameClause '
        'and trashed = false';

    final drive.FileList list = await api.files.list(
      q: query,
      spaces: 'drive',
      pageSize: 10,
      $fields: 'files(id, name, parents, trashed)',
    );

    final List<drive.File> matches = (list.files ?? <drive.File>[])
        .where(
          (drive.File file) =>
              file.id != null &&
              file.trashed != true &&
              (file.parents?.contains(folderId) ?? false),
        )
        .toList(growable: false);
    if (matches.isEmpty) {
      return null;
    }

    for (final String preferredName in searchNames) {
      for (final drive.File file in matches) {
        if (file.name == preferredName) {
          return file;
        }
      }
    }
    return matches.first;
  }

  Future<bool> _folderHasAnyFiles(drive.DriveApi api, String folderId) async {
    final String escapedFolderId = _escapeQueryValue(folderId);
    final drive.FileList children = await api.files.list(
      q: "'$escapedFolderId' in parents and trashed = false",
      spaces: 'drive',
      pageSize: 1,
      $fields: 'files(id)',
    );
    return (children.files ?? const <drive.File>[]).isNotEmpty;
  }

  Future<drive.File?> _findPopulatedFolder(
    drive.DriveApi api,
    List<drive.File> folders,
  ) async {
    for (final drive.File folder in folders) {
      final String? id = folder.id;
      if (id != null && id.isNotEmpty && await _folderHasAnyFiles(api, id)) {
        return folder;
      }
    }
    return null;
  }

  Future<drive.File> _pickBestLegacyFolder(
    drive.DriveApi api,
    List<drive.File> legacyFolders,
  ) async {
    if (legacyFolders.length == 1) {
      return legacyFolders.single;
    }
    final drive.File? populated = await _findPopulatedFolder(
      api,
      legacyFolders,
    );
    if (populated != null) {
      return populated;
    }
    for (final drive.File folder in legacyFolders) {
      if (folder.appProperties?[_legacyRootFolderAppPropertyKey] ==
          AppConfig.rootFolderAppPropertyValue) {
        return folder;
      }
    }
    return legacyFolders.first;
  }

  Future<String> _adoptLegacyFolder(
    drive.DriveApi api,
    drive.File legacyFolder,
  ) async {
    final String id = legacyFolder.id!;
    final Map<String, String> nextProps = <String, String>{
      for (final MapEntry<String, String?> entry
          in (legacyFolder.appProperties ?? const <String, String?>{}).entries)
        if (entry.value != null) entry.key: entry.value!,
      AppConfig.rootFolderAppPropertyKey: AppConfig.rootFolderAppPropertyValue,
    };

    try {
      await api.files.update(
        drive.File()
          ..name = AppConfig.cloudFolderName
          ..appProperties = nextProps,
        id,
        $fields: 'id, name, appProperties',
      );
    } catch (_) {
      // Folder adoption still succeeds even if metadata/rename patch fails.
    }
    return id;
  }

  Future<void> _trashDuplicateFolders(
    drive.DriveApi api,
    List<drive.File> duplicates,
  ) async {
    for (final drive.File duplicate in duplicates) {
      final String? duplicateId = duplicate.id;
      if (duplicateId == null || duplicateId.isEmpty) {
        continue;
      }
      try {
        await api.files.update(
          drive.File()..trashed = true,
          duplicateId,
          $fields: 'id, trashed',
        );
      } catch (_) {
        // Trashing an empty duplicate is best-effort.
      }
    }
  }

  Future<T> _withDriveApi<T>(
    Future<T> Function(drive.DriveApi api) action,
  ) async {
    final http.Client client = await _sessionSource
        .createAuthenticatedHttpClient();
    try {
      final drive.DriveApi api = _driveApiFactory(client);
      return await action(api);
    } on CloudStorageException {
      rethrow;
    } on drive.DetailedApiRequestError catch (error) {
      throw CloudStorageException(
        error.message ?? 'Google Drive API request failed.',
        code: 'gdrive_api_${error.status ?? 'error'}',
        cause: error,
      );
    } on drive.ApiRequestError catch (error) {
      throw CloudStorageException(
        error.message ?? 'Google Drive API request failed.',
        code: 'gdrive_api_error',
        cause: error,
      );
    } catch (error) {
      throw CloudStorageException(
        'Unexpected Google Drive failure: $error',
        code: 'gdrive_unexpected_error',
        cause: error,
      );
    } finally {
      client.close();
    }
  }

  bool _isValidChildAudioFile(
    drive.File file, {
    required String lockedFolderId,
  }) {
    if (file.id == null || file.id!.isEmpty) {
      return false;
    }
    if (file.trashed == true) {
      return false;
    }
    final List<String>? parents = file.parents;
    if (parents != null && !parents.contains(lockedFolderId)) {
      return false;
    }
    return GoogleDriveAudioFormats.isSupportedCloudAudio(
      fileName: file.name,
      mimeType: file.mimeType,
    );
  }

  void _assertFileInsideLockedFolder(
    drive.File file, {
    required String remoteFileId,
    required String lockedFolderId,
  }) {
    if (file.trashed == true) {
      throw CloudStorageException(
        'Access denied: file "$remoteFileId" is in trash.',
        code: 'file_trashed',
      );
    }
    final List<String>? parents = file.parents;
    if (parents == null || !parents.contains(lockedFolderId)) {
      throw CloudStorageException(
        'Access denied: file "$remoteFileId" is outside the isolated '
        '"${AppConfig.cloudFolderName}" folder.',
        code: 'folder_isolation_violation',
      );
    }
  }

  CloudAudioFile _mapDriveFileToAudioFile(drive.File file) {
    final String fileName = file.name ?? file.id ?? 'Unknown Track';
    final Map<String, String?> props =
        file.appProperties ?? const <String, String?>{};
    final String? customTitle = _readAppProperty(props, 'title');
    final String title = (customTitle != null && customTitle.isNotEmpty)
        ? customTitle
        : GoogleDriveAudioFormats.deriveTitleFromFileName(fileName);
    final String? ytId = _readAppProperty(props, 'yt_id');
    final String? sourceUrl = (ytId != null && ytId.isNotEmpty)
        ? 'https://www.youtube.com/watch?v=$ytId'
        : null;

    return CloudAudioFile(
      remoteFileId: file.id!,
      cloudType: CloudProviderType.googleDrive,
      fileName: fileName,
      title: title,
      artist: _readAppProperty(props, 'artist'),
      album: _readAppProperty(props, 'album'),
      durationMs: int.tryParse(_readAppProperty(props, 'duration_ms') ?? ''),
      mimeType: file.mimeType,
      fileSizeBytes: int.tryParse(file.size ?? ''),
      sourceUrl: sourceUrl,
    );
  }

  String? _readAppProperty(Map<String, String?> props, String suffix) {
    final String? fluteValue = props['flute_$suffix'];
    if (fluteValue != null && fluteValue.trim().isNotEmpty) {
      return fluteValue.trim();
    }
    final String? legacyValue = props['airloop_$suffix'];
    if (legacyValue != null && legacyValue.trim().isNotEmpty) {
      return legacyValue.trim();
    }
    return null;
  }

  String? _extractYouTubeVideoId(String? sourceUrl) {
    if (sourceUrl == null || sourceUrl.trim().isEmpty) {
      return null;
    }
    final Uri? uri = Uri.tryParse(sourceUrl.trim());
    final String? v = uri?.queryParameters['v'];
    if (v != null && v.trim().length == 11) {
      return v.trim();
    }
    return null;
  }

  String _escapeQueryValue(String raw) {
    return raw.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  }
}
