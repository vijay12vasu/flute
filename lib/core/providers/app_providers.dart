import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cloud_providers/cloud_models.dart';
import '../../cloud_providers/cloud_providers.dart';
import '../../online_music/online_music.dart';
import '../../online_music/shared_http_client.dart';
import '../../stream_links/stream_link_models.dart';
import '../../stream_links/stream_links.dart';
import '../audio_metadata/artwork_tag_fixer_service.dart';
import '../database/app_database.dart';
import '../database/auto_backup_scheduler.dart';
import '../database/library_repository.dart';
import '../database/listening_stats_service.dart';
import '../database/playback_state_repository.dart';
import '../database/playlist_import_service.dart';
import '../database/playlist_repository.dart';
import '../database/recent_search_repository.dart';
import '../network/network_speed_tracker.dart';
import '../services/native_device_features.dart';
import 'audio_quality_provider.dart';
import 'core_providers.dart';
import 'playback_preferences_provider.dart';

export '../../cloud_providers/cloud_providers.dart'
    show cloudProviderRegistryProvider;
export '../../online_music/online_music.dart' show onlineMusicProvider;
export '../../stream_links/stream_links.dart'
    show streamLinkResolverRegistryProvider;
export '../audio_metadata/artwork_tag_fixer_service.dart';
export '../database/backup_file_port.dart' show backupFilePortProvider;
export '../database/listening_stats_service.dart';
export '../database/playlist_import_service.dart';
export 'audio_quality_provider.dart';
export 'core_providers.dart';
export 'playback_preferences_provider.dart';
export 'theme_surface_provider.dart';

/// Tracks active Android network transport (`wifi` vs `cellular`) refreshed on
/// startup & connectivity transitions so Smart Wi-Fi/Mobile Quality switches
/// smoothly.
final NotifierProvider<ActiveNetworkTransportController, FluteNetworkTransport>
activeNetworkTransportProvider =
    NotifierProvider<ActiveNetworkTransportController, FluteNetworkTransport>(
      ActiveNetworkTransportController.new,
    );

/// Refreshes and holds [FluteNetworkTransport].
class ActiveNetworkTransportController extends Notifier<FluteNetworkTransport> {
  @override
  FluteNetworkTransport build() {
    refresh();
    return FluteNetworkTransport.unknown;
  }

  /// Queries native connectivity transport safely, resetting pooled sockets on
  /// Wi-Fi <-> cellular transitions so dead connections never stall playback.
  Future<void> refresh() async {
    final FluteNetworkTransport next = await NativeDeviceFeatures.instance
        .getNetworkTransport();
    if (ref.mounted && next != state) {
      if (state != FluteNetworkTransport.unknown) {
        SharedHttpClientPool.instance.reset();
      }
      state = next;
    }
  }
}

/// Provides 100% local listening telemetry and Flute Wrapped aggregation.
final Provider<ListeningStatsService> listeningStatsServiceProvider =
    Provider<ListeningStatsService>(
      (Ref ref) => ListeningStatsService(ref.watch(appDatabaseProvider)),
    );

/// Provides 1-Tap Playlist Import (Spotify/YouTube/multi-line track lists).
final Provider<PlaylistImportService> playlistImportServiceProvider =
    Provider<PlaylistImportService>(
      (Ref ref) => PlaylistImportService(
        libraryRepository: ref.watch(libraryRepositoryProvider),
        playlistRepository: ref.watch(playlistRepositoryProvider),
        onlineMusic: ref.watch(onlineMusicProvider),
      ),
    );

/// Provides memory-only metadata & artwork enrichment for local/Drive tracks.
final Provider<ArtworkTagFixerService> artworkTagFixerServiceProvider =
    Provider<ArtworkTagFixerService>(
      (Ref ref) => ArtworkTagFixerService(
        libraryRepository: ref.watch(libraryRepositoryProvider),
        onlineMusic: ref.watch(onlineMusicProvider),
      ),
    );

/// Provides the [RecentSearchRepository] backing persisted recent searches and
/// quick song replay items.
final Provider<RecentSearchRepository> recentSearchRepositoryProvider =
    Provider<RecentSearchRepository>(
      (Ref ref) => RecentSearchRepository(ref.watch(appDatabaseProvider)),
    );

/// Provides the [PlaybackStateRepository] used for exact-second queue & position
/// resume across app launches.
final Provider<PlaybackStateRepository> playbackStateRepositoryProvider =
    Provider<PlaybackStateRepository>(
      (Ref ref) => PlaybackStateRepository(ref.watch(appDatabaseProvider)),
    );

/// Provides the debounced [AutoBackupScheduler] keeping `playlists.json` synced
/// automatically on YouTube track, favorite, or playlist edits.
final Provider<AutoBackupScheduler> autoBackupSchedulerProvider =
    Provider<AutoBackupScheduler>((Ref ref) {
      final AutoBackupScheduler scheduler = AutoBackupScheduler(
        backupAction: (CloudProviderType cloudType) => ref
            .read(playlistRepositoryProvider)
            .backupPlaylistsToCloud(cloudType),
      );
      ref.onDispose(scheduler.dispose);
      return scheduler;
    });

/// Provides the cloud-agnostic [LibraryRepository] backed by Drift,
/// [cloudProviderRegistryProvider], and [streamLinkResolverRegistryProvider].
final Provider<LibraryRepository> libraryRepositoryProvider =
    Provider<LibraryRepository>((Ref ref) {
      return LibraryRepository(
        database: ref.watch(appDatabaseProvider),
        registry: ref.watch(cloudProviderRegistryProvider),
        streamLinks: ref.watch(streamLinkResolverRegistryProvider),
        onlineMusic: ref.watch(onlineMusicProvider),
        qualityProvider: () {
          final PlaybackPreferences prefs = ref.read(
            playbackPreferencesProvider,
          );
          if (prefs.smartNetworkQuality) {
            if (NetworkSpeedTracker.instance.isSlowNetwork) {
              return AudioQualityMode.lowData;
            }
            final FluteNetworkTransport transport = ref.read(
              activeNetworkTransportProvider,
            );
            if (transport == FluteNetworkTransport.wifi) {
              return prefs.wifiQuality;
            }
            if (transport == FluteNetworkTransport.cellular) {
              return prefs.cellularQuality;
            }
          }
          return ref.read(audioQualityModeProvider);
        },
        onMetadataChanged: (CloudProviderType cloudType) {
          ref.read(autoBackupSchedulerProvider).schedule(cloudType);
        },
        onAfterSyncRestore:
            ({
              required CloudProviderType cloudType,
              required int cloudAccountId,
            }) async {
              await ref
                  .read(playlistRepositoryProvider)
                  .restorePlaylistsFromCloud(
                    cloudType: cloudType,
                    cloudAccountId: cloudAccountId,
                  );
            },
      );
    });

/// Provides the cloud-agnostic [PlaylistRepository] backed by Drift and
/// [cloudProviderRegistryProvider].
final Provider<PlaylistRepository> playlistRepositoryProvider =
    Provider<PlaylistRepository>((Ref ref) {
      return PlaylistRepository(
        database: ref.watch(appDatabaseProvider),
        registry: ref.watch(cloudProviderRegistryProvider),
        onPlaylistsChanged: (CloudProviderType cloudType) {
          ref.read(autoBackupSchedulerProvider).schedule(cloudType);
        },
      );
    });

/// Watches all account tracks (cloud, playlist, and saved items) for Home
/// recents and Search saved-state checks.
final allAccountTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref.watch(libraryRepositoryProvider).watchAllAccountTracks(accountId);
});

/// Watches a single track row by ID for live favorite / title updates.
final trackByIdProvider = StreamProvider.family<Track?, int>((
  Ref ref,
  int trackId,
) {
  return ref.watch(libraryRepositoryProvider).watchTrackById(trackId);
});
