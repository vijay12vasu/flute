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
      if (silent != null && ref.mounted) {
        final CloudAccount updated = await libraryRepo.upsertAccountProfile(
          silent,
        );
        if (ref.mounted &&
            state.value?.id == updated.id &&
            (state.value?.displayName != updated.displayName ||
                state.value?.rootFolderId != updated.rootFolderId)) {
          state = AsyncData<CloudAccount?>(updated);
        }
      }
      if (ref.mounted) {
        await _syncAccountBestEffort(libraryRepo, cached);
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

      state = AsyncData<CloudAccount?>(account);
    } catch (error, stackTrace) {
      state = AsyncError<CloudAccount?>(error, stackTrace);
    }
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
