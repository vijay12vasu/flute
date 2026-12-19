import 'dart:async';

import '../../cloud_providers/cloud_models.dart';

/// Callback executing the cloud backup for [cloudType].
typedef CloudBackupAction = Future<void> Function(CloudProviderType cloudType);

/// Debounced background coordinator that batches metadata mutations (track
/// adds/renames/deletes, favorite toggles, and playlist edits) into single
/// `playlists.json` uploads without blocking UI responsiveness.
class AutoBackupScheduler {
  /// Creates an [AutoBackupScheduler].
  AutoBackupScheduler({
    required this.backupAction,
    this.debounceDuration = const Duration(seconds: 2),
  });

  final CloudBackupAction backupAction;
  final Duration debounceDuration;

  Timer? _timer;
  CloudProviderType? _pendingCloudType;
  Future<void>? _inflightBackup;
  bool _disposed = false;

  /// Schedules a debounced background `playlists.json` backup for [cloudType].
  void schedule(CloudProviderType cloudType) {
    if (_disposed) {
      return;
    }
    _pendingCloudType = cloudType;
    _timer?.cancel();
    _timer = Timer(debounceDuration, () {
      unawaited(flush());
    });
  }

  /// Cancels any pending un-executed backup without triggering an upload
  /// (used before clearing local session state on logout).
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _pendingCloudType = null;
  }

  /// Executes any pending backup immediately (or joins an inflight backup).
  Future<void> flush() async {
    if (_disposed) {
      return;
    }
    _timer?.cancel();
    _timer = null;

    final CloudProviderType? target = _pendingCloudType;
    _pendingCloudType = null;
    if (target == null) {
      await _inflightBackup;
      return;
    }

    final Future<void> run = _executeSafe(target);
    _inflightBackup = run;
    await run;
    if (identical(_inflightBackup, run)) {
      _inflightBackup = null;
    }
  }

  Future<void> _executeSafe(CloudProviderType cloudType) async {
    try {
      await backupAction(cloudType);
    } catch (_) {
      // Local SQLite write already succeeded; background backup is best-effort.
    }
  }

  /// Cancels timers and releases resources cleanly.
  void dispose() {
    _disposed = true;
    cancel();
  }
}
