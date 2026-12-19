import 'dart:typed_data';

import 'cloud_models.dart';

/// Callback reporting upload progress for [CloudStorageProvider.uploadAudioFile].
typedef CloudUploadProgressCallback = void Function(
  int bytesSent,
  int totalBytes,
);

/// Contract implemented by every cloud storage integration (Google Drive V1,
/// Dropbox/OneDrive V2, etc.).
///
/// UI, database, playlists, and audio playback layers must depend strictly on
/// this interface and never import concrete provider implementations directly.
abstract interface class CloudStorageProvider {
  /// Identifies the cloud backend this provider implements.
  CloudProviderType get providerType;

  /// Prompts the user to authenticate and returns their account metadata.
  Future<CloudAccountProfile> signIn();

  /// Signs out of the active cloud session and clears provider-scoped credentials.
  Future<void> signOut();

  /// Returns the currently authenticated account if a session exists, or `null`.
  Future<CloudAccountProfile?> getCurrentAccount();

  /// Finds or creates the dedicated isolated folder (`AppConfig.cloudFolderName`)
  /// tagged with the Flute root marker and returns its remote folder ID.
  Future<String> ensureRootFolder();

  /// Lists audio files strictly inside the isolated root folder.
  Future<List<CloudAudioFile>> listAudioFiles();

  /// Resolves an authenticated remote stream URL and headers for [remoteFileId],
  /// verifying the file resides inside the isolated root folder.
  Future<CloudStreamSource> getStreamSource(String remoteFileId);

  /// Uploads an audio file strictly into the isolated root folder.
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  });

  /// Deletes an audio file owned by the isolated root folder.
  Future<void> deleteFile(String remoteFileId);

  /// Updates the song title metadata of a file strictly inside the isolated
  /// root folder and returns the updated [CloudAudioFile].
  Future<CloudAudioFile> renameFile(String remoteFileId, String newTitle);

  /// Returns storage quota details for the connected cloud account.
  Future<CloudStorageQuota> getStorageQuota();

  /// Saves a lightweight JSON metadata file (such as `playlists.json`) strictly
  /// inside the isolated root folder.
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  });

  /// Loads a lightweight JSON metadata file strictly from the isolated root
  /// folder, returning `null` if it does not exist yet.
  Future<String?> loadMetadataFile({required String fileName});

  /// Fetches up to [maxBytes] (at most 64 KB) from the beginning of
  /// [remoteFileId] strictly inside the isolated root folder for in-memory
  /// audio tag parsing. Never writes audio bytes to disk.
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  });
}

/// Provider-agnostic exception thrown by [CloudStorageProvider] implementations.
class CloudStorageException implements Exception {
  /// Creates a [CloudStorageException].
  const CloudStorageException(this.message, {this.code, this.cause});

  final String message;
  final String? code;
  final Object? cause;

  @override
  String toString() =>
      'CloudStorageException(code: $code, message: $message, cause: $cause)';
}
