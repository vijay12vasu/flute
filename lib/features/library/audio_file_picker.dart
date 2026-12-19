import 'dart:io' as io;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cloud_providers/cloud_models.dart';
import '../../core/audio_metadata/audio_tag_parser.dart';

/// Abstraction over native file picking so [LibraryScreen] uploads remain
/// testable without platform channels.
abstract interface class AudioFilePicker {
  /// Prompts the user to pick one or more local audio files for upload.
  Future<List<CloudUploadRequest>> pickAudioFiles();
}

/// Reads at most [AudioTagParser.defaultHeaderBytes] (`64 KB`) from a local
/// audio file and parses Title, Artist, and Album purely in memory.
Future<ParsedAudioMetadata> readLocalAudioHeaderMetadata({
  required String filePath,
  required String fileName,
}) async {
  final BytesBuilder builder = BytesBuilder(copy: false);
  try {
    final io.File file = io.File(filePath);
    if (await file.exists()) {
      await for (final List<int> chunk in file.openRead(
        0,
        AudioTagParser.defaultHeaderBytes,
      )) {
        builder.add(chunk);
        if (builder.length >= AudioTagParser.defaultHeaderBytes) {
          break;
        }
      }
    }
  } catch (_) {
    // Fall back safely to filename metadata if local header cannot be read.
  }

  return AudioTagParser.parse(
    headerBytes: builder.takeBytes(),
    fileName: fileName,
  );
}

/// Default [AudioFilePicker] backed by `file_picker`.
class FilePickerAudioFilePicker implements AudioFilePicker {
  /// Creates a [FilePickerAudioFilePicker].
  const FilePickerAudioFilePicker();

  static const List<String> _supportedExtensions = <String>[
    'mp3',
    'm4a',
    'flac',
    'opus',
    'ogg',
    'wav',
  ];

  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async {
    final List<PlatformFile> files = await FilePicker.pickFiles(
      dialogTitle: 'Select Audio Files to Upload',
      type: FileType.custom,
      allowedExtensions: _supportedExtensions,
    );

    final List<CloudUploadRequest> requests = <CloudUploadRequest>[];
    for (final PlatformFile file in files) {
      final String? path = file.path;
      if (path == null || path.trim().isEmpty) {
        continue;
      }
      final ParsedAudioMetadata parsed = await readLocalAudioHeaderMetadata(
        filePath: path,
        fileName: file.name,
      );
      int? fileSizeBytes;
      try {
        final io.File localFile = io.File(path);
        if (await localFile.exists()) {
          final int len = await localFile.length();
          if (len > 0) {
            fileSizeBytes = len;
          }
        }
      } catch (_) {
        fileSizeBytes = null;
      }
      requests.add(
        CloudUploadRequest(
          sourceFilePath: path,
          fileName: file.name,
          title: parsed.title,
          artist: parsed.artist,
          album: parsed.album,
          fileSizeBytes: fileSizeBytes,
        ),
      );
    }
    return requests;
  }
}

/// Provides the active [AudioFilePicker].
final Provider<AudioFilePicker> audioFilePickerProvider =
    Provider<AudioFilePicker>((Ref ref) => const FilePickerAudioFilePicker());
