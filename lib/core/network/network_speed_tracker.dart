import 'package:flutter/foundation.dart';

/// Lightweight in-memory network speed & latency tracker used by Auto
/// (Network-Smart) audio quality selection to keep weak mobile connections
/// responsive (`48–64 kbps` low-bitrate mode when response latency exceeds
/// `900ms` or a playback stall occurs).
class NetworkSpeedTracker {
  NetworkSpeedTracker._({DateTime Function()? nowProvider})
    : _nowProvider = nowProvider ?? DateTime.now;

  /// Shared singleton tracker instance.
  static final NetworkSpeedTracker instance = NetworkSpeedTracker._();

  /// Any response slower than `900ms` triggers temporary slow-network protection.
  static const Duration slowLatencyThreshold = Duration(milliseconds: 900);

  /// Consecutive fast responses below `400ms` clear slow-network mode early.
  static const Duration fastLatencyThreshold = Duration(milliseconds: 400);

  /// Maximum duration a slow-network classification holds without re-trigger.
  static const Duration slowHoldDuration = Duration(minutes: 5);

  final DateTime Function() _nowProvider;
  DateTime? _slowUntil;
  int _consecutiveFastHits = 0;

  /// Whether network responses or playback stalls recently indicated weak
  /// connectivity.
  bool get isSlowNetwork {
    final DateTime? until = _slowUntil;
    if (until == null) {
      return false;
    }
    if (!_nowProvider().isBefore(until)) {
      _slowUntil = null;
      return false;
    }
    return true;
  }

  /// Records observed HTTP or extractor round-trip [elapsed] latency.
  void recordLatency(Duration elapsed) {
    if (elapsed >= slowLatencyThreshold) {
      markSlow();
      return;
    }
    if (elapsed <= fastLatencyThreshold && isSlowNetwork) {
      _consecutiveFastHits += 1;
      if (_consecutiveFastHits >= 2) {
        _slowUntil = null;
        _consecutiveFastHits = 0;
      }
    } else if (elapsed > fastLatencyThreshold) {
      _consecutiveFastHits = 0;
    }
  }

  /// Immediately marks the active network as slow (e.g., on `3.5s` playback
  /// stall recovery) so subsequent fallback resolution requests `48 kbps`.
  void markSlow() {
    _slowUntil = _nowProvider().add(slowHoldDuration);
    _consecutiveFastHits = 0;
  }

  /// Resets recorded network speed state cleanly (primarily for unit tests).
  @visibleForTesting
  void reset() {
    _slowUntil = null;
    _consecutiveFastHits = 0;
  }
}
