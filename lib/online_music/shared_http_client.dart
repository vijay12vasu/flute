import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Shared HTTP Keep-Alive connection pool across online catalogs and lyrics
/// lookups, avoiding repeated TCP/TLS handshakes during rapid typing & search.
class SharedHttpClientPool {
  SharedHttpClientPool._();

  static final SharedHttpClientPool instance = SharedHttpClientPool._();

  http.Client? _sharedClient;

  /// Returns a custom client if [customFactory] is supplied (e.g. unit tests),
  /// or the shared persistent keep-alive [http.Client].
  http.Client acquire({http.Client Function()? customFactory}) {
    if (customFactory != null) {
      return customFactory();
    }
    return _sharedClient ??= http.Client();
  }

  /// Releases [client] only when created from a one-off [customFactory].
  void release(http.Client client, {http.Client Function()? customFactory}) {
    if (customFactory != null) {
      client.close();
    }
  }

  /// Closes the shared keep-alive connection pool.
  void close() {
    _sharedClient?.close();
    _sharedClient = null;
  }

  /// Drops the stale keep-alive socket pool after a mobile network handoff.
  void reset() => close();
}

/// Retries one request once after a stale connection failure. Provider calls
/// reacquire their client on each invocation, so the retry uses a fresh pool.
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
    error is http.ClientException ||
    error is TimeoutException;
