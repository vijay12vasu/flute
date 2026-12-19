import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Extracted lightweight audio metadata from an in-memory header slice or
/// normalized filename fallback.
@immutable
class ParsedAudioMetadata {
  /// Creates a [ParsedAudioMetadata].
  const ParsedAudioMetadata({
    required this.title,
    this.artist,
    this.album,
    this.hasEmbeddedTitle = false,
  });

  final String title;
  final String? artist;
  final String? album;

  /// Whether [title] came from an embedded ID3v2/MP4 tag rather than filename
  /// fallback.
  final bool hasEmbeddedTitle;
}

/// Pure-Dart parser extracting Title, Artist, and Album from small in-memory
/// header slices (ID3v2 for MP3, `moov/udta/meta/ilst` atoms for MP4/M4A) with
/// smart filename formatting fallback.
///
/// Never reads or caches full audio files on disk.
abstract final class AudioTagParser {
  /// Maximum header slice size inspected in memory (`64 KB`).
  static const int defaultHeaderBytes = 65536;

  static final RegExp _leadingTrackNumberPattern = RegExp(
    r'^\d{1,3}(?:\s*[-._]\s*|\.\s+)',
  );
  static final RegExp _artistTitleSplitPattern = RegExp(r'\s+[-–—]\s+');

  /// Parses [headerBytes] (up to 64 KB) for [fileName] and optional [mimeType],
  /// safely falling back to normalized filename metadata if tags are absent or
  /// malformed.
  static ParsedAudioMetadata parse({
    required Uint8List headerBytes,
    required String fileName,
    String? mimeType,
  }) {
    final Uint8List slice = headerBytes.length > defaultHeaderBytes
        ? Uint8List.sublistView(headerBytes, 0, defaultHeaderBytes)
        : headerBytes;

    String? title;
    String? artist;
    String? album;

    if (_looksLikeId3v2(slice)) {
      final _ExtractedTags id3 = _parseId3v2(slice);
      title = id3.title;
      artist = id3.artist;
      album = id3.album;
    } else if (_looksLikeMp4(slice, fileName: fileName, mimeType: mimeType)) {
      final _ExtractedTags mp4 = _parseMp4Atoms(slice);
      title = mp4.title;
      artist = mp4.artist;
      album = mp4.album;
    }

    final String? cleanedTitle = _cleanOrNull(title);
    final ParsedAudioMetadata fallback = parseFromFileName(fileName);
    return ParsedAudioMetadata(
      title: cleanedTitle ?? fallback.title,
      artist: _cleanOrNull(artist) ?? fallback.artist,
      album: _cleanOrNull(album) ?? fallback.album,
      hasEmbeddedTitle: cleanedTitle != null,
    );
  }

  /// Derives clean Title and optional Artist from [fileName].
  static ParsedAudioMetadata parseFromFileName(String fileName) {
    final String nameOnly = _stripExtension(_basename(fileName))
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (nameOnly.isEmpty) {
      return ParsedAudioMetadata(
        title: fileName.trim().isEmpty ? 'Unknown Track' : fileName,
      );
    }

    final String withoutTrackNum = nameOnly
        .replaceFirst(_leadingTrackNumberPattern, '')
        .trim();
    final String candidate = withoutTrackNum.isNotEmpty
        ? withoutTrackNum
        : nameOnly;

    final RegExpMatch? splitMatch = _artistTitleSplitPattern.firstMatch(
      candidate,
    );
    if (splitMatch != null) {
      final String left = candidate.substring(0, splitMatch.start).trim();
      final String right = candidate.substring(splitMatch.end).trim();
      if (left.isNotEmpty && right.isNotEmpty) {
        return ParsedAudioMetadata(title: right, artist: left);
      }
    }

    return ParsedAudioMetadata(title: candidate);
  }

  static bool _looksLikeId3v2(Uint8List bytes) {
    return bytes.length >= 10 &&
        bytes[0] == 0x49 && // I
        bytes[1] == 0x44 && // D
        bytes[2] == 0x33; // 3
  }

  static bool _looksLikeMp4(
    Uint8List bytes, {
    required String fileName,
    String? mimeType,
  }) {
    if (bytes.length >= 8 &&
        bytes[4] == 0x66 && // f
        bytes[5] == 0x74 && // t
        bytes[6] == 0x79 && // y
        bytes[7] == 0x70) {
      return true;
    }
    final String lowerName = fileName.toLowerCase();
    final String lowerMime = (mimeType ?? '').toLowerCase();
    return lowerName.endsWith('.m4a') ||
        lowerName.endsWith('.mp4') ||
        lowerMime == 'audio/mp4' ||
        lowerMime == 'audio/x-m4a';
  }

  static _ExtractedTags _parseId3v2(Uint8List bytes) {
    if (bytes.length < 10) {
      return const _ExtractedTags();
    }

    final int majorVersion = bytes[3];
    if (majorVersion < 2 || majorVersion > 4) {
      return const _ExtractedTags();
    }

    final int flags = bytes[5];
    final int tagSize = _readSyncSafeInt(bytes, 6);
    if (tagSize <= 0) {
      return const _ExtractedTags();
    }

    final int tagEnd = math.min(10 + tagSize, bytes.length);
    int offset = 10;

    // Skip extended header if present (bit 6).
    if ((flags & 0x40) != 0 && majorVersion >= 3 && offset + 4 <= tagEnd) {
      final int extSize = majorVersion == 4
          ? _readSyncSafeInt(bytes, offset)
          : 4 + _readUint32BE(bytes, offset);
      if (extSize > 0) {
        offset = math.min(offset + extSize, tagEnd);
      }
    }

    String? title;
    String? artist;
    String? album;

    final int headerLen = majorVersion == 2 ? 6 : 10;
    while (offset + headerLen <= tagEnd) {
      if (bytes[offset] == 0) {
        break; // Reached padding.
      }

      final String frameId;
      final int frameSize;
      if (majorVersion == 2) {
        frameId = latin1.decode(bytes.sublist(offset, offset + 3));
        frameSize =
            (bytes[offset + 3] << 16) |
            (bytes[offset + 4] << 8) |
            bytes[offset + 5];
      } else {
        frameId = latin1.decode(bytes.sublist(offset, offset + 4));
        frameSize = majorVersion == 4
            ? _readSyncSafeInt(bytes, offset + 4)
            : _readUint32BE(bytes, offset + 4);
      }

      if (frameSize <= 0) {
        break;
      }

      final int payloadStart = offset + headerLen;
      final int payloadEnd = math.min(payloadStart + frameSize, tagEnd);
      if (payloadStart >= tagEnd) {
        break;
      }

      if (frameId == 'TIT2' || frameId == 'TT2') {
        title ??= _decodeId3Text(bytes.sublist(payloadStart, payloadEnd));
      } else if (frameId == 'TPE1' || frameId == 'TP1') {
        artist ??= _decodeId3Text(bytes.sublist(payloadStart, payloadEnd));
      } else if (frameId == 'TALB' || frameId == 'TAL') {
        album ??= _decodeId3Text(bytes.sublist(payloadStart, payloadEnd));
      }

      if (title != null && artist != null && album != null) {
        break;
      }

      if (payloadStart + frameSize > tagEnd) {
        break;
      }
      offset = payloadStart + frameSize;
    }

    return _ExtractedTags(title: title, artist: artist, album: album);
  }

  static String? _decodeId3Text(Uint8List payload) {
    if (payload.isEmpty) {
      return null;
    }
    final int encoding = payload[0];
    final Uint8List raw = payload.length > 1
        ? Uint8List.sublistView(payload, 1)
        : Uint8List(0);
    if (raw.isEmpty) {
      return null;
    }

    String decoded;
    switch (encoding) {
      case 0: // ISO-8859-1
        decoded = latin1.decode(raw, allowInvalid: true);
      case 1: // UTF-16 with BOM
        decoded = _decodeUtf16WithBom(raw);
      case 2: // UTF-16BE without BOM
        decoded = _decodeUtf16(raw, littleEndian: false);
      case 3: // UTF-8
        decoded = utf8.decode(raw, allowMalformed: true);
      default:
        decoded = utf8.decode(raw, allowMalformed: true);
    }
    return _cleanOrNull(decoded);
  }

  static _ExtractedTags _parseMp4Atoms(Uint8List bytes) {
    final _ExtractedTags acc = _walkMp4Container(
      bytes,
      start: 0,
      end: bytes.length,
      depth: 0,
    );
    return acc;
  }

  static _ExtractedTags _walkMp4Container(
    Uint8List bytes, {
    required int start,
    required int end,
    required int depth,
  }) {
    if (depth > 6) {
      return const _ExtractedTags();
    }

    String? title;
    String? artist;
    String? album;
    int offset = start;

    while (offset + 8 <= end) {
      final int rawSize = _readUint32BE(bytes, offset);
      final String type = latin1.decode(bytes.sublist(offset + 4, offset + 8));

      int headerLen = 8;
      int boxSize = rawSize;
      if (rawSize == 1) {
        if (offset + 16 > end) {
          break;
        }
        boxSize = _readUint64BE(bytes, offset + 8);
        headerLen = 16;
      } else if (rawSize == 0) {
        boxSize = end - offset;
      }

      if (boxSize < headerLen) {
        break;
      }

      final int payloadStart = offset + headerLen;
      final int boxEnd = math.min(offset + boxSize, end);

      if (type == 'moov' || type == 'udta' || type == 'ilst') {
        final _ExtractedTags nested = _walkMp4Container(
          bytes,
          start: payloadStart,
          end: boxEnd,
          depth: depth + 1,
        );
        title ??= nested.title;
        artist ??= nested.artist;
        album ??= nested.album;
      } else if (type == 'meta') {
        // MP4 `meta` full-box has 4 bytes of version/flags before children.
        final int metaChildStart = payloadStart + 4;
        if (metaChildStart < boxEnd) {
          final _ExtractedTags nested = _walkMp4Container(
            bytes,
            start: metaChildStart,
            end: boxEnd,
            depth: depth + 1,
          );
          title ??= nested.title;
          artist ??= nested.artist;
          album ??= nested.album;
        }
      } else if (type == '\u00A9nam') {
        title ??= _extractMp4DataText(bytes, payloadStart, boxEnd);
      } else if (type == '\u00A9ART') {
        artist ??= _extractMp4DataText(bytes, payloadStart, boxEnd);
      } else if (type == '\u00A9alb') {
        album ??= _extractMp4DataText(bytes, payloadStart, boxEnd);
      }

      if (title != null && artist != null && album != null) {
        break;
      }
      if (offset + boxSize > end) {
        break;
      }
      offset = boxEnd;
    }

    return _ExtractedTags(title: title, artist: artist, album: album);
  }

  static String? _extractMp4DataText(Uint8List bytes, int start, int end) {
    int offset = start;
    while (offset + 8 <= end) {
      final int size = _readUint32BE(bytes, offset);
      final String type = latin1.decode(bytes.sublist(offset + 4, offset + 8));
      if (size < 8) {
        break;
      }
      final int boxEnd = math.min(offset + size, end);
      if (type == 'data' && offset + 16 <= boxEnd) {
        final int dataType = _readUint32BE(bytes, offset + 8);
        final Uint8List textBytes = bytes.sublist(offset + 16, boxEnd);
        if (dataType == 2) {
          return _cleanOrNull(_decodeUtf16(textBytes, littleEndian: false));
        }
        return _cleanOrNull(utf8.decode(textBytes, allowMalformed: true));
      }
      if (offset + size > end) {
        break;
      }
      offset = boxEnd;
    }
    return null;
  }

  static String _decodeUtf16WithBom(Uint8List bytes) {
    if (bytes.length < 2) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return _decodeUtf16(Uint8List.sublistView(bytes, 2), littleEndian: true);
    }
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return _decodeUtf16(Uint8List.sublistView(bytes, 2), littleEndian: false);
    }
    return _decodeUtf16(bytes, littleEndian: false);
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final List<int> codeUnits = <int>[];
    for (int i = 0; i + 1 < bytes.length; i += 2) {
      final int unit = littleEndian
          ? (bytes[i] | (bytes[i + 1] << 8))
          : ((bytes[i] << 8) | bytes[i + 1]);
      if (unit == 0) {
        break;
      }
      codeUnits.add(unit);
    }
    return String.fromCharCodes(codeUnits);
  }

  static int _readSyncSafeInt(Uint8List bytes, int offset) {
    return ((bytes[offset] & 0x7F) << 21) |
        ((bytes[offset + 1] & 0x7F) << 14) |
        ((bytes[offset + 2] & 0x7F) << 7) |
        (bytes[offset + 3] & 0x7F);
  }

  static int _readUint32BE(Uint8List bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  static int _readUint64BE(Uint8List bytes, int offset) {
    int value = 0;
    for (int i = 0; i < 8; i++) {
      value = (value << 8) | bytes[offset + i];
    }
    return value;
  }

  static String? _cleanOrNull(String? raw) {
    if (raw == null) {
      return null;
    }
    final String cleaned = raw.replaceAll('\u0000', '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static String _basename(String path) {
    final int slash = path.lastIndexOf('/');
    final int backslash = path.lastIndexOf(r'\');
    final int sep = slash > backslash ? slash : backslash;
    return sep >= 0 ? path.substring(sep + 1) : path;
  }

  static String _stripExtension(String fileName) {
    final int dot = fileName.lastIndexOf('.');
    if (dot <= 0) {
      return fileName;
    }
    return fileName.substring(0, dot);
  }
}

class _ExtractedTags {
  const _ExtractedTags({this.title, this.artist, this.album});

  final String? title;
  final String? artist;
  final String? album;
}
