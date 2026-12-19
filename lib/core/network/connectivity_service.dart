import 'dart:async';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';

/// Abstraction for lightweight online reachability checks (since Flute is
/// 100% online-only).
abstract interface class ConnectivityService {
  /// Performs an active reachability check and returns `true` when online.
  Future<bool> checkOnline();

  /// Emits connectivity transitions detected by checks or monitoring.
  Stream<bool> get onStatusChanged;

  /// Releases internal resources.
  void dispose();
}

/// Default [ConnectivityService] using lightweight DNS reachability probes.
class DnsConnectivityService implements ConnectivityService {
  /// Creates a [DnsConnectivityService].
  DnsConnectivityService({
    this.probeHost = 'dns.google',
    this.timeout = const Duration(seconds: 3),
  });

  final String probeHost;
  final Duration timeout;
  final StreamController<bool> _controller = StreamController<bool>.broadcast();
  bool? _lastKnownOnline;

  @override
  Stream<bool> get onStatusChanged => _controller.stream;

  @override
  Future<bool> checkOnline() async {
    if (kIsWeb) {
      _emitIfChanged(true);
      return true;
    }

    try {
      final List<io.InternetAddress> addresses =
          await io.InternetAddress.lookup(probeHost).timeout(timeout);
      final bool online = addresses.isNotEmpty;
      _emitIfChanged(online);
      return online;
    } on io.SocketException {
      _emitIfChanged(false);
      return false;
    } on TimeoutException {
      _emitIfChanged(false);
      return false;
    } catch (_) {
      _emitIfChanged(false);
      return false;
    }
  }

  void _emitIfChanged(bool online) {
    if (_lastKnownOnline != online && !_controller.isClosed) {
      _lastKnownOnline = online;
      _controller.add(online);
    }
  }

  @override
  void dispose() {
    _controller.close();
  }
}
