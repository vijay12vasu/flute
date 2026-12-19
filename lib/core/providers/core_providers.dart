import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../security/secure_storage_service.dart';

/// Provides the singleton Drift [AppDatabase] instance for lightweight metadata.
final Provider<AppDatabase> appDatabaseProvider = Provider<AppDatabase>((
  Ref ref,
) {
  final AppDatabase db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Provides the [SecureStorageService] used for session/token persistence.
final Provider<SecureStorageService> secureStorageServiceProvider =
    Provider<SecureStorageService>((Ref ref) => const SecureStorageService());
