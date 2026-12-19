import 'package:flutter/foundation.dart';

/// Canonical source type keys persisted on `Tracks.sourceType`.
abstract final class TrackSourceTypes {
  /// Track stored in an isolated connected cloud folder (`drive.file`).
  static const String cloud = 'cloud';

  /// Track referencing a user-picked local audio file in Guest Mode.
  static const String local = 'local';

  /// Track streamed on demand via a YouTube share link (audio-only).
  static const String youtube = 'youtube';

  /// Full-length track streamed on demand via Online Search (e.g. JioSaavn).
  static const String online = 'online';
}

/// Audio quality / network bandwidth preference used for stream-link playback.
enum AudioQualityMode {
  lowData(
    storageKey: 'low_data',
    label: 'Low Data',
    subtitle: '48–64 kbps • Saves mobile data',
    targetBitrateBps: 56000,
    maxPreferredBitrateBps: 72000,
  ),
  balanced(
    storageKey: 'balanced',
    label: 'Balanced / Fast',
    subtitle: '96–128 kbps • Recommended',
    targetBitrateBps: 112000,
    maxPreferredBitrateBps: 144000,
  ),
  high(
    storageKey: 'high',
    label: 'High',
    subtitle: 'Highest available bitrate',
    targetBitrateBps: null,
    maxPreferredBitrateBps: null,
  );

  const AudioQualityMode({
    required this.storageKey,
    required this.label,
    required this.subtitle,
    required this.targetBitrateBps,
    required this.maxPreferredBitrateBps,
  });

  final String storageKey;
  final String label;
  final String subtitle;
  final int? targetBitrateBps;
  final int? maxPreferredBitrateBps;

  /// Parses [storageKey], defaulting to [AudioQualityMode.balanced].
  static AudioQualityMode fromStorageKey(String? raw) {
    for (final AudioQualityMode mode in AudioQualityMode.values) {
      if (mode.storageKey == raw) {
        return mode;
      }
    }
    return AudioQualityMode.balanced;
  }
}

/// Lightweight song metadata extracted from an external audio stream link.
///
/// Audio binaries are never downloaded or saved locally.
@immutable
class StreamLinkMetadata {
  /// Creates a [StreamLinkMetadata].
  const StreamLinkMetadata({
    required this.sourceType,
    required this.canonicalUrl,
    required this.remoteId,
    required this.title,
    this.durationMs,
    this.mimeType,
  });

  final String sourceType;
  final String canonicalUrl;
  final String remoteId;
  final String title;
  final int? durationMs;
  final String? mimeType;
}

/// Byte-range audio stream factory accepting half-open `[start, end)` offsets.
typedef AudioByteStreamFactory = Stream<List<int>> Function(int start, int end);

/// Direct online audio-only stream descriptor resolved on demand before playback.
@immutable
class ResolvedAudioStream {
  /// Creates a [ResolvedAudioStream].
  const ResolvedAudioStream({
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
  final AudioByteStreamFactory? byteStreamFactory;
  final int? contentLength;
  final String? contentType;
}

/// Exception thrown by [StreamLinkResolver] implementations.
class StreamLinkException implements Exception {
  /// Creates a [StreamLinkException].
  const StreamLinkException(
    this.message, {
    this.code,
    this.isUnavailable = false,
  });

  final String message;
  final String? code;
  final bool isUnavailable;

  @override
  String toString() => 'StreamLinkException(${code ?? 'error'}): $message';
}
