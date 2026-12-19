import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers/core_providers.dart';
import 'cloud_provider_registry.dart';
import 'cloud_storage_provider.dart';
import 'google_drive/google_drive_auth_client.dart';
import 'google_drive/google_drive_storage_provider.dart';

/// Provides the [CloudProviderRegistry] populated with all supported cloud
/// storage connectors.
///
/// Concrete provider imports are confined to this file and its subpackages.
final Provider<CloudProviderRegistry> cloudProviderRegistryProvider =
    Provider<CloudProviderRegistry>((Ref ref) {
      final GoogleSignInDriveSessionSource googleSession =
          GoogleSignInDriveSessionSource(
            secureStorage: ref.watch(secureStorageServiceProvider),
          );
      final CloudStorageProvider googleDriveProvider =
          GoogleDriveStorageProvider(sessionSource: googleSession);

      return CloudProviderRegistry(<CloudStorageProvider>[googleDriveProvider]);
    });
