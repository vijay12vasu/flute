import 'package:flutter/foundation.dart';

/// Supported storage modes & BYOS providers for Flute accounts.
enum CloudProviderType {
  googleDrive('google_drive', 'Google Drive'),
  dropbox('dropbox', 'Dropbox'),
  oneDrive('one_drive', 'OneDrive'),
  localDevice('local_device', 'Device Mode');

  const CloudProviderType(this.storageKey, this.displayName);

  /// Stable serialized identifier stored in SQLite metadata.
  final String storageKey;

  /// Human-readable cloud provider or storage mode label.
  final String displayName;

  /// Whether this storage mode connects to an authenticated remote cloud drive.
  bool get isCloud => this != CloudProviderType.localDevice;

  /// Resolves a [CloudProviderType] from its persisted [storageKey].
  static CloudProviderType fromStorageKey(String key) {
    return CloudProviderType.values.firstWhere(
      (CloudProviderType type) => type.storageKey == key,
      orElse: () => throw ArgumentError.value(
        key,
        'key',
        'Unsupported cloud provider storage key',
      ),
    );
  }
}

/// Authenticated cloud account metadata returned by a [CloudStorageProvider].
@immutable
class CloudAccountProfile {
  /// Creates an immutable [CloudAccountProfile].
  const CloudAccountProfile({
    required this.providerType,
    required this.accountId,
    required this.email,
    this.displayName,
    this.rootFolderId,
  });

  final CloudProviderType providerType;
  final String accountId;
  final String email;
  final String? displayName;
  final String? rootFolderId;

  /// Returns a copy with updated fields.
  CloudAccountProfile copyWith({
    CloudProviderType? providerType,
    String? accountId,
    String? email,
    String? displayName,
    String? rootFolderId,
  }) {
    return CloudAccountProfile(
      providerType: providerType ?? this.providerType,
      accountId: accountId ?? this.accountId,
      email: email ?? this.email,
      displayName: displayName ?? this.displayName,
      rootFolderId: rootFolderId ?? this.rootFolderId,
    );
  }
}

/// Lightweight audio file metadata returned by a cloud provider.
///
/// Never holds raw audio bytes or local cached file paths.
@immutable
class CloudAudioFile {
  /// Creates an immutable [CloudAudioFile].
  const CloudAudioFile({
    required this.remoteFileId,
    required this.cloudType,
    required this.fileName,
    required this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.mimeType,
    this.fileSizeBytes,
    this.sourceUrl,
  });

  final String remoteFileId;
  final CloudProviderType cloudType;
  final String fileName;
  final String title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final String? mimeType;
  final int? fileSizeBytes;
  final String? sourceUrl;
}

/// Remote streaming target, HTTP headers, or optional in-memory byte-range
/// factory for online playback.
///
/// Flute streams directly from [streamUri] or via [byteStreamFactory]
/// without downloading or caching audio files on disk.
@immutable
class CloudStreamSource {
  /// Creates an immutable [CloudStreamSource].
  const CloudStreamSource({
    required this.streamUri,
    this.headers = const <String, String>{},
    this.expiresAt,
    this.byteStreamFactory,
    this.contentLength,
    this.contentType,
  });

  final Uri streamUri;
  final Map<String, String> headers;
  final DateTime? expiresAt;
  final Stream<List<int>> Function(int start, int end)? byteStreamFactory;
  final int? contentLength;
  final String? contentType;
}

/// Metadata and local source pointer for uploading an audio file to the
/// provider's isolated Flute Music folder.
@immutable
class CloudUploadRequest {
  /// Creates an immutable [CloudUploadRequest].
  const CloudUploadRequest({
    this.sourceFilePath = '',
    required this.fileName,
    this.mimeType,
    this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.fileSizeBytes,
    this.streamFactory,
    this.externalSourceUrl,
  });

  final String sourceFilePath;
  final String fileName;
  final String? mimeType;
  final String? title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final int? fileSizeBytes;
  final Stream<List<int>> Function()? streamFactory;
  final String? externalSourceUrl;
}

/// Cloud storage quota usage reported by a [CloudStorageProvider].
@immutable
class CloudStorageQuota {
  /// Creates an immutable [CloudStorageQuota].
  const CloudStorageQuota({
    required this.usedBytes,
    this.limitBytes,
    this.driveUsedBytes,
  });

  final int usedBytes;
  final int? limitBytes;
  final int? driveUsedBytes;

  /// Normalized usage (`0.0` to `1.0`) when [limitBytes] is available.
  double? get usageRatio {
    final int? limit = limitBytes;
    if (limit == null || limit <= 0) {
      return null;
    }
    return (usedBytes / limit).clamp(0.0, 1.0);
  }
}
