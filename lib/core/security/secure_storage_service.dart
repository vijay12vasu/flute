import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Provider-agnostic wrapper around [FlutterSecureStorage] for sensitive
/// session values such as OAuth tokens or account identifiers.
///
/// Audio files must never be written to device storage.
class SecureStorageService {
  /// Creates a [SecureStorageService] backed by [FlutterSecureStorage].
  const SecureStorageService({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  /// Persists a sensitive string [value] under [key].
  Future<void> write({required String key, required String value}) {
    return _storage.write(key: key, value: value);
  }

  /// Reads a previously stored value for [key], or `null` if absent.
  Future<String?> read({required String key}) {
    return _storage.read(key: key);
  }

  /// Removes the value associated with [key].
  Future<void> delete({required String key}) {
    return _storage.delete(key: key);
  }

  /// Clears all entries managed by Flute in secure storage.
  Future<void> clearAll() {
    return _storage.deleteAll();
  }
}
