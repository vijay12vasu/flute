import 'dart:convert';
import 'dart:io' as io;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/app_config.dart';

/// Abstraction for exporting and importing `flute_backup.json` metadata
/// backups so Guest Mode & UI screens remain cleanly testable.
abstract interface class BackupFilePort {
  /// Prompts the user to save [jsonContent] as [AppConfig.guestBackupFileName].
  /// Returns `true` if saved, `false` if canceled.
  Future<bool> exportBackupJson(String jsonContent);

  /// Prompts the user to pick a `.json` backup file and returns its decoded
  /// text, or `null` if canceled.
  Future<String?> pickBackupJson();
}

/// Default [BackupFilePort] powered by `file_picker`.
class FilePickerBackupFilePort implements BackupFilePort {
  /// Creates a [FilePickerBackupFilePort].
  const FilePickerBackupFilePort();

  @override
  Future<bool> exportBackupJson(String jsonContent) async {
    final Uri? outputUri = await FilePicker.saveFile(
      dialogTitle: 'Export ${AppConfig.appName} Backup',
      fileName: AppConfig.guestBackupFileName,
      bytes: utf8.encode(jsonContent),
    );
    return outputUri != null && outputUri.toString().trim().isNotEmpty;
  }

  @override
  Future<String?> pickBackupJson() async {
    final List<PlatformFile> files = await FilePicker.pickFiles(
      dialogTitle: 'Restore ${AppConfig.appName} Backup',
      type: FileType.custom,
      allowedExtensions: const <String>['json'],
    );
    if (files.isEmpty) {
      return null;
    }
    final PlatformFile first = files.first;
    final String? path = first.path;
    if (path != null && path.trim().isNotEmpty) {
      final io.File file = io.File(path);
      if (await file.exists()) {
        return file.readAsString();
      }
    }
    return null;
  }
}

/// Provides the active [BackupFilePort].
final Provider<BackupFilePort> backupFilePortProvider =
    Provider<BackupFilePort>((Ref ref) => const FilePickerBackupFilePort());
