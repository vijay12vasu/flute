import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Shared HTTP Keep-Alive connection pool across online catalogs and lyrics
/// lookups, avoiding repeated TCP/TLS handshakes during rapid typing & search.
class SharedHttpClientPool {
  SharedHttpClientPool._();

  static final SharedHttpClientPool instance = SharedHttpClientPool._();

  http.Client? _sharedClient;

  /// Returns a custom client if [customFactory] is supplied (e.g. unit tests),
  /// or the shared persistent keep-alive [http.Client] configured for fast
  /// mobile handoffs.
  http.Client acquire({http.Client Function()? customFactory}) {
    if (customFactory != null) {
      return customFactory();
    }
    final http.Client? existing = _sharedClient;
    if (existing != null) {
      return existing;
    }
    final HttpClient ioClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 6
      ..autoUncompress = true;
    return _sharedClient = IOClient(ioClient);
  }

  /// Releases [client] only when created from a one-off [customFactory].
  void release(http.Client client, {http.Client Function()? customFactory}) {
    if (customFactory != null) {
      client.close();
    }
  }

  /// Swaps out the shared keep-alive connection pool and closes the old client
  /// gracefully (`force: false`) so active streams drain without interruption.
  void close() {
    final http.Client? stale = _sharedClient;
    _sharedClient = null;
    stale?.close();
  }

  /// Drops the stale keep-alive socket pool after a network handoff.
  void reset() => close();
}

/// Retries one request once after a transient socket/TLS connection failure.
/// Provider calls reacquire their client on each invocation, so the retry uses
/// a fresh socket pool.
Future<T> retryOnceWithFreshHttpClient<T>(Future<T> Function() request) async {
  try {
    return await request();
  } catch (error) {
    if (!_isStaleHttpSocketError(error)) rethrow;
    SharedHttpClientPool.instance.reset();
    return request();
  }
}

bool _isStaleHttpSocketError(Object error) =>
    error is SocketException ||
    error is HandshakeException ||
    error is http.ClientException;
