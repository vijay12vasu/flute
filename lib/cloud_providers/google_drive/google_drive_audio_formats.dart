import '../cloud_storage_provider.dart';

/// Supported audio container extensions and MIME mappings for Google Drive
/// uploads and metadata normalization.
abstract final class GoogleDriveAudioFormats {
  /// Canonical extension-to-MIME lookup table.
  static const Map<String, String> extensionToMimeType = <String, String>{
    '.mp3': 'audio/mpeg',
    '.m4a': 'audio/mp4',
    '.aac': 'audio/aac',
    '.flac': 'audio/flac',
    '.opus': 'audio/opus',
    '.ogg': 'audio/ogg',
    '.wav': 'audio/wav',
    '.webm': 'audio/webm',
  };

  /// All MIME types accepted when uploading or indexing audio files.
  static const Set<String> supportedMimeTypes = <String>{
    'audio/mpeg',
    'audio/mp3',
    'audio/mp4',
    'audio/x-m4a',
    'audio/aac',
    'audio/flac',
    'audio/x-flac',
    'audio/opus',
    'audio/ogg',
    'audio/wav',
    'audio/x-wav',
    'audio/wave',
    'audio/webm',
    'video/webm',
  };

  /// Resolves and validates the MIME type for an upload [fileName] and optional
  /// [explicitMimeType].
  ///
  /// Throws a [CloudStorageException] if the audio format is unsupported.
  static String resolveMimeType({
    required String fileName,
    String? explicitMimeType,
  }) {
    if (explicitMimeType != null && explicitMimeType.trim().isNotEmpty) {
      final String normalized = explicitMimeType.trim().toLowerCase();
      if (supportedMimeTypes.contains(normalized)) {
        return normalized;
      }
    }

    final String ext = _extension(fileName).toLowerCase();
    final String? mapped = extensionToMimeType[ext];
    if (mapped != null) {
      return mapped;
    }

    throw CloudStorageException(
      'Unsupported audio format for "$fileName". Supported: MP3, M4A, AAC, FLAC, OPUS, OGG, WAV, WEBM.',
      code: 'unsupported_audio_format',
    );
  }

  /// Returns `true` when [fileName] / [mimeType] represents a playable audio
  /// file inside `Flute Music` (excluding JSON metadata and other non-audio
  /// files, while accepting `.mp3`, `.m4a`, `.aac`, `.flac`, `.wav`, `.ogg`,
  /// `.webm`, `.opus` even when Google Drive reports `video/webm` or `application/ogg`).
  static bool isSupportedCloudAudio({
    required String? fileName,
    required String? mimeType,
  }) {
    final String lowerMime = (mimeType ?? '').trim().toLowerCase();
    final String ext = fileName == null
        ? ''
        : _extension(fileName).toLowerCase();
    if (ext == '.json' || lowerMime == 'application/json') {
      return false;
    }
    if (lowerMime.startsWith('audio/')) {
      return true;
    }
    if (lowerMime == 'application/ogg') {
      return true;
    }
    if (lowerMime == 'video/webm' && ext == '.webm') {
      return true;
    }
    return extensionToMimeType.containsKey(ext);
  }

  /// Derives a clean track title by stripping the file extension from [fileName].
  static String deriveTitleFromFileName(String fileName) {
    final String name = _basename(fileName);
    final int dotIndex = name.lastIndexOf('.');
    if (dotIndex <= 0) {
      return name;
    }
    final String base = name.substring(0, dotIndex).trim();
    return base.isEmpty ? name : base;
  }

  static String _basename(String path) {
    final int slash = path.lastIndexOf('/');
    final int backslash = path.lastIndexOf(r'\');
    final int sep = slash > backslash ? slash : backslash;
    return sep >= 0 ? path.substring(sep + 1) : path;
  }

  static String _extension(String fileName) {
    final String name = _basename(fileName);
    final int dotIndex = name.lastIndexOf('.');
    if (dotIndex <= 0 || dotIndex == name.length - 1) {
      return '';
    }
    return name.substring(dotIndex);
  }
}
