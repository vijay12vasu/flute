import 'cloud_models.dart';
import 'cloud_storage_provider.dart';

/// Resolves concrete [CloudStorageProvider] instances by [CloudProviderType].
///
/// Keeps UI, sync repositories, and playback decoupled from specific cloud SDKs
/// so additional providers (Dropbox, OneDrive) can be registered in V2.
class CloudProviderRegistry {
  /// Creates a [CloudProviderRegistry] from a list of [providers].
  CloudProviderRegistry(Iterable<CloudStorageProvider> providers)
    : _providers = Map<CloudProviderType, CloudStorageProvider>.unmodifiable(
        <CloudProviderType, CloudStorageProvider>{
          for (final CloudStorageProvider provider in providers)
            provider.providerType: provider,
        },
      );

  final Map<CloudProviderType, CloudStorageProvider> _providers;

  /// Registered provider types available in this build.
  List<CloudProviderType> get registeredTypes =>
      List<CloudProviderType>.unmodifiable(_providers.keys);

  /// Returns whether a provider is registered for [type].
  bool supports(CloudProviderType type) => _providers.containsKey(type);

  /// Returns the [CloudStorageProvider] registered for [type].
  ///
  /// Throws a [CloudStorageException] if [type] is not registered.
  CloudStorageProvider resolve(CloudProviderType type) {
    final CloudStorageProvider? provider = _providers[type];
    if (provider == null) {
      throw CloudStorageException(
        'No cloud storage provider registered for ${type.displayName}.',
        code: 'provider_not_registered',
      );
    }
    return provider;
  }
}
