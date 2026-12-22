import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../audio/playback_providers.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../cloud_providers/cloud_storage_provider.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';

/// Manages the active connected account session (Google Drive Cloud Mode or
/// local Guest Device Mode) across app launch, initial sync, backup restore,
/// Guest-to-Cloud upgrade, and full account logout.
class AuthSessionController extends AsyncNotifier<CloudAccount?> {
  bool _backgroundRefreshStarted = false;

  @override
  Future<CloudAccount?> build() async {
    final LibraryRepository libraryRepo = ref.watch(libraryRepositoryProvider);
    final CloudAccount? activeAccount = await libraryRepo.getAnyActiveAccount();
    if (activeAccount != null) {
      if (activeAccount.cloudType.isCloud && !_backgroundRefreshStarted) {
        _backgroundRefreshStarted = true;
        unawaited(_refreshCloudSessionInBackground(activeAccount));
      }
      return activeAccount;
    }

    try {
      final CloudStorageProvider provider = ref
          .read(cloudProviderRegistryProvider)
          .resolve(CloudProviderType.googleDrive);
      final CloudAccountProfile? restored = await provider.getCurrentAccount();
      if (restored != null) {
        final CloudAccount account = await libraryRepo.upsertAccountProfile(
          restored,
        );
        unawaited(_syncAccountBestEffort(libraryRepo, account));
        return account;
      }
    } catch (_) {
      // Silent restore failure leaves user cleanly on OnboardingScreen.
    }
    return null;
  }

  Future<void> _refreshCloudSessionInBackground(CloudAccount cached) async {
    try {
      final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
      final CloudStorageProvider provider = ref
          .read(cloudProviderRegistryProvider)
          .resolve(cached.cloudType);
      final CloudAccountProfile? silent = await provider.getCurrentAccount();
      CloudAccount active = cached;
      if (silent != null && ref.mounted) {
        active = await libraryRepo.upsertAccountProfile(silent);
        if (ref.mounted &&
            state.value?.id == active.id &&
            (state.value?.displayName != active.displayName ||
                state.value?.rootFolderId != active.rootFolderId)) {
          state = AsyncData<CloudAccount?>(active);
        }
      }
      if (ref.mounted) {
        await _syncAccountBestEffort(libraryRepo, active);
      }
    } catch (_) {
      // Silent background refresh must never block cold boot or throw UI errors.
    }
  }

  Future<void> _syncAccountBestEffort(
    LibraryRepository libraryRepo,
    CloudAccount account,
  ) async {
    if (!account.cloudType.isCloud) {
      return;
    }
    try {
      await libraryRepo.syncAccountLibrary(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        autoRestorePlaylists: true,
      );
      if (ref.mounted) {
        final CloudAccount? refreshed = await libraryRepo.getActiveAccount(
          account.cloudType,
        );
        if (ref.mounted &&
            refreshed != null &&
            state.value?.id == refreshed.id &&
            state.value?.rootFolderId != refreshed.rootFolderId) {
          state = AsyncData<CloudAccount?>(refreshed);
        }
      }
    } catch (_) {
      // Best-effort silent background sync.
    }
  }

  /// Signs in to Google Drive (`drive.file` only), syncs the locked folder's
  /// track metadata into Drift, and automatically restores `playlists.json`.
  Future<void> connectGoogleDrive() async {
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);

    state = const AsyncLoading<CloudAccount?>();
    try {
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      try {
        await libraryRepo.syncAccountLibrary(
          cloudAccountId: account.id,
          cloudType: CloudProviderType.googleDrive,
          autoRestorePlaylists: true,
        );
      } catch (_) {
        // Initial sync/restore errors can be retried from Library/Settings.
      }

      final CloudAccount refreshed =
          await libraryRepo.getActiveAccount(CloudProviderType.googleDrive) ??
          account;
      state = AsyncData<CloudAccount?>(refreshed);
    } catch (error, stackTrace) {
      state = AsyncError<CloudAccount?>(error, stackTrace);
    }
  }

  /// Runs a full bidirectional cloud sync:
  /// 1. Flushes any pending debounced backup writes.
  /// 2. Ensures/migrates the isolated Drive folder and syncs all audio files.
  /// 3. Restores playlists, track order, favorites, and saved online tracks.
  /// 4. Pushes the merged state back to `playlists.json` in Google Drive.
  Future<LibrarySyncResult> syncNow({CloudAccount? account}) async {
    final CloudAccount? target = account ?? state.value;
    if (target == null || !target.cloudType.isCloud) {
      return const LibrarySyncResult(
        totalRemoteCount: 0,
        upsertedCount: 0,
        prunedCount: 0,
      );
    }

    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    final PlaylistRepository playlistRepo = ref.read(
      playlistRepositoryProvider,
    );

    await ref.read(autoBackupSchedulerProvider).flush();

    final LibrarySyncResult result = await libraryRepo.syncAccountLibrary(
      cloudAccountId: target.id,
      cloudType: target.cloudType,
      autoRestorePlaylists: false,
    );
    await playlistRepo.restorePlaylistsFromCloud(
      cloudType: target.cloudType,
      cloudAccountId: target.id,
    );
    await playlistRepo.backupPlaylistsToCloud(target.cloudType);

    if (ref.mounted) {
      final CloudAccount? refreshed = await libraryRepo.getActiveAccount(
        target.cloudType,
      );
      if (ref.mounted &&
          refreshed != null &&
          state.value?.id == refreshed.id &&
          state.value?.rootFolderId != refreshed.rootFolderId) {
        state = AsyncData<CloudAccount?>(refreshed);
      }
    }

    return result;
  }

  /// Starts or resumes on-device Guest Mode without Google Sign-In.
  Future<void> continueAsGuest() async {
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    state = const AsyncLoading<CloudAccount?>();
    try {
      final CloudAccount guest = await libraryRepo.connectGuestSession();
      state = AsyncData<CloudAccount?>(guest);
    } catch (error, stackTrace) {
      state = AsyncError<CloudAccount?>(error, stackTrace);
    }
  }

  /// Enters Guest Mode and imports playlists/favorites/links from a user-picked
  /// `flute_backup.json` payload.
  Future<PlaylistRestoreResult> restoreGuestBackup(String rawJson) async {
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    final PlaylistRepository playlistRepo = ref.read(
      playlistRepositoryProvider,
    );
    final CloudAccount? current = state.value;
    final CloudAccount account =
        current ?? await libraryRepo.connectGuestSession();
    final PlaylistRestoreResult result = await playlistRepo.importBackupJson(
      rawJson,
      cloudAccountId: account.id,
      targetCloudType: account.cloudType,
    );
    state = AsyncData<CloudAccount?>(account);
    return result;
  }

  /// Upgrades an active Guest Mode session into Google Drive Cloud Mode,
  /// merging existing Guest playlists, favorites, and pasted URLs into the
  /// signed-in Drive account without data loss.
  Future<void> upgradeGuestToGoogleCloud() async {
    final CloudAccount? currentGuest = state.value;
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    final PlaylistRepository playlistRepo = ref.read(
      playlistRepositoryProvider,
    );

    state = const AsyncLoading<CloudAccount?>();
    try {
      final CloudAccount cloudAccount = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );
      if (currentGuest != null &&
          currentGuest.cloudType == CloudProviderType.localDevice) {
        await libraryRepo.mergeGuestPlaylistsIntoCloudAccount(
          guestAccountId: currentGuest.id,
          targetCloudAccountId: cloudAccount.id,
          targetCloudType: CloudProviderType.googleDrive,
        );
      }

      try {
        await libraryRepo.syncAccountLibrary(
          cloudAccountId: cloudAccount.id,
          cloudType: CloudProviderType.googleDrive,
          autoRestorePlaylists: true,
        );
        await playlistRepo.backupPlaylistsToCloud(
          CloudProviderType.googleDrive,
        );
      } catch (_) {
        // Best-effort post-upgrade sync/backup; retryable in Library/Settings.
      }

      state = AsyncData<CloudAccount?>(cloudAccount);
    } catch (error, stackTrace) {
      state = AsyncError<CloudAccount?>(error, stackTrace);
    }
  }

  /// Logs out of the active cloud account: cancels pending backups, stops
  /// playback, disconnects/signs out from Google Sign-In so the next login shows
  /// the account chooser, clears the local Drift cache (without touching Drive
  /// files), and routes back to OnboardingScreen.
  Future<void> disconnect() async {
    final CloudAccount? account = state.value;
    ref.read(autoBackupSchedulerProvider).cancel();
    await ref.read(playbackControllerProvider.notifier).clearQueue();

    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    if (account != null) {
      try {
        await libraryRepo.disconnectAccount(
          cloudAccountId: account.id,
          cloudType: account.cloudType,
        );
      } catch (_) {
        // Ensure local session cache clears cleanly even if offline.
      }
    }
    await libraryRepo.clearLocalSessionCache();
    state = const AsyncData<CloudAccount?>(null);
  }
}

/// Provides the current authenticated [CloudAccount] session (or `null`).
final AsyncNotifierProvider<AuthSessionController, CloudAccount?>
authSessionProvider =
    AsyncNotifierProvider<AuthSessionController, CloudAccount?>(
      AuthSessionController.new,
    );
