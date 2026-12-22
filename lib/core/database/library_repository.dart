import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../audio/playable_track.dart';
import '../../cloud_providers/cloud_models.dart';
import '../../cloud_providers/cloud_provider_registry.dart';
import '../../cloud_providers/cloud_storage_provider.dart';
import '../../online_music/online_music_models.dart';
import '../../online_music/online_music_provider.dart';
import '../../stream_links/stream_link_models.dart';
import '../../stream_links/stream_link_resolver.dart';
import '../audio_metadata/audio_tag_parser.dart';
import '../config/app_config.dart';
import '../utils/rate_limited_executor.dart';
import 'app_database.dart';

/// Summary of a cloud-to-Drift library metadata synchronization pass.
@immutable
class LibrarySyncResult {
  /// Creates a [LibrarySyncResult].
  const LibrarySyncResult({
    required this.totalRemoteCount,
    required this.upsertedCount,
    required this.prunedCount,
  });

  final int totalRemoteCount;
  final int upsertedCount;
  final int prunedCount;
}

/// Result of scanning pending [CloudUploadRequest]s against existing tracks in
/// the connected `Flute Music` folder.
@immutable
class DuplicateUploadAnalysis {
  /// Creates a [DuplicateUploadAnalysis].
  const DuplicateUploadAnalysis({
    required this.duplicates,
    required this.uniqueRequests,
  });

  final List<CloudUploadRequest> duplicates;
  final List<CloudUploadRequest> uniqueRequests;

  bool get hasDuplicates => duplicates.isNotEmpty;
}

/// Progress snapshot emitted while uploading a batch of audio files.
@immutable
class MultiUploadProgress {
  /// Creates a [MultiUploadProgress].
  const MultiUploadProgress({
    required this.fileIndex,
    required this.totalFiles,
    required this.fileName,
    required this.bytesSent,
    required this.totalBytes,
  });

  final int fileIndex;
  final int totalFiles;
  final String fileName;
  final int bytesSent;
  final int totalBytes;

  /// Normalized progress (`0.0` to `1.0`) for the current file.
  double get fileFraction =>
      totalBytes <= 0 ? 0 : (bytesSent / totalBytes).clamp(0.0, 1.0);
}

/// Cloud-agnostic repository synchronizing remote audio metadata and connected
/// cloud accounts into Drift SQLite tables.
///
/// Audio bytes are never cached or stored locally.
class LibraryRepository {
  /// Creates a [LibraryRepository].
  LibraryRepository({
    required AppDatabase database,
    required this._registry,
    StreamLinkResolverRegistry? streamLinks,
    this._onlineMusic,
    AudioQualityMode Function()? qualityProvider,
    RateLimitedExecutor? executor,
    this.onMetadataChanged,
    this.onAfterSyncRestore,
  }) : _db = database,
       _streamLinks =
           streamLinks ??
           StreamLinkResolverRegistry(const <StreamLinkResolver>[]),
       _qualityProvider = qualityProvider ?? _defaultQuality,
       _executor = executor ?? RateLimitedExecutor();

  static AudioQualityMode _defaultQuality() => AudioQualityMode.balanced;

  final AppDatabase _db;
  final CloudProviderRegistry _registry;
  final StreamLinkResolverRegistry _streamLinks;
  final OnlineMusicProvider? _onlineMusic;
  final AudioQualityMode Function() _qualityProvider;
  final RateLimitedExecutor _executor;

  /// Optional callback notified whenever track metadata / YouTube links /
  /// favorites mutate so automatic cloud backup can be scheduled.
  final void Function(CloudProviderType cloudType)? onMetadataChanged;

  /// Optional callback invoked after [syncAccountLibrary] succeeds to
  /// automatically restore `playlists.json` (YouTube links, custom titles,
  /// favorites, and playlists) on fresh logins or reinstalls.
  final Future<void> Function({
    required CloudProviderType cloudType,
    required int cloudAccountId,
  })?
  onAfterSyncRestore;

  /// Returns the [Track] with primary key [trackId], or `null` if missing.
  Future<Track?> getTrackById(int trackId) {
    return (_db.select(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(trackId))
          ..limit(1))
        .getSingleOrNull();
  }

  /// Signs in via the provider for [cloudType], persists account metadata in
  /// [CloudAccounts], and returns the stored row.
  Future<CloudAccount> connectAccount(CloudProviderType cloudType) async {
    if (!cloudType.isCloud) {
      return connectGuestSession();
    }
    final CloudStorageProvider provider = _registry.resolve(cloudType);
    final CloudAccountProfile profile = await provider.signIn();
    return upsertAccountProfile(profile);
  }

  /// Creates or activates the local on-device Guest Mode session (`Device Mode`)
  /// with zero Google Sign-In or cloud dependency.
  Future<CloudAccount> connectGuestSession() {
    return upsertAccountProfile(
      const CloudAccountProfile(
        providerType: CloudProviderType.localDevice,
        accountId: 'guest_device',
        email: AppConfig.guestAccountEmail,
        displayName: 'Guest Listener',
        rootFolderId: 'local_device',
      ),
    );
  }

  /// Returns the currently active cloud or Guest session, preferring cloud
  /// accounts when multiple rows exist.
  Future<CloudAccount?> getAnyActiveAccount() async {
    final List<CloudAccount> active =
        await (_db.select(_db.cloudAccounts)
              ..where(($CloudAccountsTable tbl) => tbl.isActive.equals(true))
              ..orderBy(<OrderingTerm Function($CloudAccountsTable)>[
                ($CloudAccountsTable tbl) => OrderingTerm.desc(tbl.id),
              ]))
            .get();
    if (active.isEmpty) {
      return null;
    }
    for (final CloudAccount acc in active) {
      if (acc.cloudType.isCloud) {
        return acc;
      }
    }
    return active.first;
  }

  /// Inserts or updates a connected [CloudAccountProfile] in Drift.
  Future<CloudAccount> upsertAccountProfile(CloudAccountProfile profile) {
    final CloudAccountsCompanion companion = CloudAccountsCompanion(
      cloudType: Value<CloudProviderType>(profile.providerType),
      accountEmail: Value<String>(profile.email),
      displayName: Value<String?>(profile.displayName),
      rootFolderId: Value<String?>(profile.rootFolderId),
      isActive: const Value<bool>(true),
    );

    return _db
        .into(_db.cloudAccounts)
        .insertReturning(
          companion,
          onConflict: DoUpdate<$CloudAccountsTable, CloudAccount>(
            (_) => CloudAccountsCompanion(
              displayName: Value<String?>(profile.displayName),
              rootFolderId: Value<String?>(profile.rootFolderId),
              isActive: const Value<bool>(true),
            ),
            target: <Column<Object>>[
              _db.cloudAccounts.cloudType,
              _db.cloudAccounts.accountEmail,
            ],
          ),
        );
  }

  /// Returns the currently active account for [cloudType], or `null`.
  Future<CloudAccount?> getActiveAccount(CloudProviderType cloudType) {
    return (_db.select(_db.cloudAccounts)
          ..where(
            ($CloudAccountsTable tbl) =>
                tbl.cloudType.equalsValue(cloudType) &
                tbl.isActive.equals(true),
          )
          ..limit(1))
        .getSingleOrNull();
  }

  /// Signs out from the remote provider (or local Guest session) and marks
  /// the local account inactive.
  Future<void> disconnectAccount({
    required int cloudAccountId,
    required CloudProviderType cloudType,
  }) async {
    if (cloudType.isCloud) {
      final CloudStorageProvider provider = _registry.resolve(cloudType);
      await provider.signOut();
    }
    await (_db.update(_db.cloudAccounts)
          ..where(($CloudAccountsTable tbl) => tbl.id.equals(cloudAccountId)))
        .write(const CloudAccountsCompanion(isActive: Value<bool>(false)));
  }

  /// Fetches the connected provider's cloud storage quota, or an empty
  /// on-device quota in Guest Mode.
  Future<CloudStorageQuota> getStorageQuota(CloudProviderType cloudType) async {
    if (!cloudType.isCloud) {
      return const CloudStorageQuota(usedBytes: 0, limitBytes: null);
    }
    return _registry.resolve(cloudType).getStorageQuota();
  }

  /// Clears all local Drift metadata (`PlaybackStates`, `PlaylistTracks`,
  /// `Playlists`, `Tracks`, `CloudAccounts`) and cached in-memory stream URLs
  /// for logout/switching accounts without modifying remote cloud files.
  Future<void> clearLocalSessionCache() async {
    _streamLinks.clearAllCaches();
    _onlineMusic?.clearCache();
    await _db.transaction(() async {
      await _db.delete(_db.playbackStates).go();
      await _db.delete(_db.playlistTracks).go();
      await _db.delete(_db.playlists).go();
      await _db.delete(_db.tracks).go();
      await _db.delete(_db.cloudAccounts).go();
    });
  }

  /// Synchronizes remote audio metadata from [cloudType] into Drift [Tracks]:
  /// - Ensures the isolated root folder exists and updates `rootFolderId`.
  /// - Upserts all remote cloud tracks while preserving custom titles,
  ///   favorites, play stats, and saved YouTube link tracks.
  /// - Prunes stale `'cloud'` tracks missing from the remote folder.
  /// - Automatically restores `playlists.json` when [autoRestorePlaylists] is
  ///   `true` so YouTube links, playlists, and favorites survive reinstalls.
  Future<LibrarySyncResult> syncAccountLibrary({
    required int cloudAccountId,
    required CloudProviderType cloudType,
    bool autoRestorePlaylists = true,
  }) async {
    final CloudStorageProvider provider = _registry.resolve(cloudType);
    final String rootFolderId = await provider.ensureRootFolder();
    final List<CloudAudioFile> remoteFiles = await provider.listAudioFiles();

    int prunedCount = 0;
    await _db.transaction(() async {
      await (_db.update(_db.cloudAccounts)
            ..where(($CloudAccountsTable tbl) => tbl.id.equals(cloudAccountId)))
          .write(
            CloudAccountsCompanion(rootFolderId: Value<String?>(rootFolderId)),
          );

      final List<Track> existingCloudTracks =
          (await getAllAccountTracks(cloudAccountId))
              .where((Track t) => t.sourceType == TrackSourceTypes.cloud)
              .toList(growable: false);
      final Map<String, Track> existingByRemoteId = <String, Track>{
        for (final Track track in existingCloudTracks)
          track.remoteFileId: track,
      };

      for (final CloudAudioFile file in remoteFiles) {
        final Track? existing = existingByRemoteId[file.remoteFileId];
        await _upsertTrack(
          cloudAccountId: cloudAccountId,
          file: file,
          preserveExistingTitle: existing?.hasCustomTitle ?? false,
        );
      }

      final List<String> remoteIds = remoteFiles
          .map((CloudAudioFile file) => file.remoteFileId)
          .toList(growable: false);

      if (remoteIds.isEmpty) {
        prunedCount =
            await (_db.delete(_db.tracks)..where(
                  ($TracksTable tbl) =>
                      tbl.cloudAccountId.equals(cloudAccountId) &
                      tbl.sourceType.equals(TrackSourceTypes.cloud),
                ))
                .go();
      } else {
        prunedCount =
            await (_db.delete(_db.tracks)..where(
                  ($TracksTable tbl) =>
                      tbl.cloudAccountId.equals(cloudAccountId) &
                      tbl.sourceType.equals(TrackSourceTypes.cloud) &
                      tbl.remoteFileId.isNotIn(remoteIds),
                ))
                .go();
      }
    });

    await _enrichMissingMetadata(
      provider: provider,
      cloudAccountId: cloudAccountId,
      remoteFiles: remoteFiles,
    );

    if (autoRestorePlaylists && onAfterSyncRestore != null) {
      try {
        await onAfterSyncRestore!(
          cloudType: cloudType,
          cloudAccountId: cloudAccountId,
        );
      } catch (_) {
        // Reinstall/login auto-restore is best-effort so offline/missing JSON
        // never blocks displaying synced Drive audio files.
      }
    }

    return LibrarySyncResult(
      totalRemoteCount: remoteFiles.length,
      upsertedCount: remoteFiles.length,
      prunedCount: prunedCount,
    );
  }

  /// Checks [requests] against already-synced tracks for [cloudAccountId]
  /// (by normalized song title or matching size + title) to prevent duplicate
  /// cloud uploads.
  Future<DuplicateUploadAnalysis> findDuplicateUploadMatches({
    required int cloudAccountId,
    required List<CloudUploadRequest> requests,
  }) async {
    final List<Track> existing = (await getTracksForAccount(cloudAccountId))
        .where(
          (Track t) =>
              t.sourceType == TrackSourceTypes.cloud ||
              t.sourceType == TrackSourceTypes.local,
        )
        .toList(growable: false);
    final Set<String> existingTitles = <String>{
      for (final Track t in existing) _normalizeSongTitle(t.title),
    };
    final Set<int> existingSizes = <int>{
      for (final Track t in existing)
        if (t.fileSizeBytes != null && t.fileSizeBytes! > 0) t.fileSizeBytes!,
    };

    final List<CloudUploadRequest> duplicates = <CloudUploadRequest>[];
    final List<CloudUploadRequest> unique = <CloudUploadRequest>[];

    for (final CloudUploadRequest req in requests) {
      final String candidateTitle = _normalizeSongTitle(
        req.title?.trim().isNotEmpty == true
            ? req.title!
            : AudioTagParser.parseFromFileName(req.fileName).title,
      );
      final String rawBaseTitle = _normalizeSongTitle(
        AudioTagParser.parseFromFileName(req.fileName).title,
      );
      final bool titleMatch =
          existingTitles.contains(candidateTitle) ||
          existingTitles.contains(rawBaseTitle);
      final bool sizeMatch =
          req.fileSizeBytes != null &&
          req.fileSizeBytes! > 0 &&
          existingSizes.contains(req.fileSizeBytes);

      if (titleMatch ||
          (sizeMatch && candidateTitle.isNotEmpty && titleMatch)) {
        duplicates.add(req);
      } else if (sizeMatch) {
        duplicates.add(req);
      } else {
        unique.add(req);
      }
    }

    return DuplicateUploadAnalysis(
      duplicates: List<CloudUploadRequest>.unmodifiable(duplicates),
      uniqueRequests: List<CloudUploadRequest>.unmodifiable(unique),
    );
  }

  /// Renames a song's [title] locally in Drift (`hasCustomTitle = true`) and
  /// updates remote metadata in the locked cloud folder.
  Future<Track> renameTrack({
    required Track track,
    required String newTitle,
  }) async {
    final String trimmed = newTitle.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(newTitle, 'newTitle', 'Title cannot be empty.');
    }

    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(track.id))).write(
      TracksCompanion(
        title: Value<String>(trimmed),
        hasCustomTitle: const Value<bool>(true),
      ),
    );

    if (track.sourceType == TrackSourceTypes.cloud) {
      try {
        await _registry
            .resolve(track.cloudType)
            .renameFile(track.remoteFileId, trimmed);
      } catch (_) {
        // Local custom title is preserved and synced via playlists.json backup.
      }
    }

    final Track updated = await (_db.select(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(track.id))).getSingle();
    onMetadataChanged?.call(updated.cloudType);
    return updated;
  }

  /// Builds the canonical Drift `remoteFileId` for an online catalog track.
  static String onlineRemoteFileId(OnlineTrackResult track) =>
      'online:${track.providerId}:${track.remoteId}';

  /// Saves an [OnlineTrackResult] to Drift [Tracks] (or returns the existing row
  /// if already saved) with `sourceType = 'online'` and zero local audio bytes.
  ///
  /// [inLibrary] defaults to `false` for Online Search tracks added to a playlist
  /// or favorited so Library Vault stays exclusively Drive + Pasted URLs; pass
  /// `inLibrary: true` for user-pasted YouTube or direct audio URLs.
  Future<Track> addOnlineTrack({
    required int cloudAccountId,
    required CloudProviderType cloudType,
    required OnlineTrackResult track,
    bool inLibrary = false,
  }) async {
    final String remoteId = onlineRemoteFileId(track);
    final Track? existing =
        await (_db.select(_db.tracks)
              ..where(
                ($TracksTable tbl) =>
                    tbl.cloudAccountId.equals(cloudAccountId) &
                    tbl.remoteFileId.equals(remoteId),
              )
              ..limit(1))
            .getSingleOrNull();

    final String resolvedProvider = OnlineSourceProviders.normalize(
      explicitProvider: track.providerId,
      remoteFileId: remoteId,
      sourceUrl: track.encryptedMediaUrl,
    );

    if (existing != null) {
      final bool needsSourceUpdate =
          existing.sourceUrl != track.encryptedMediaUrl;
      final bool needsProviderUpdate =
          existing.sourceProvider != resolvedProvider;
      final bool promoteToLibrary = !existing.inLibrary && inLibrary;
      final bool needsArtistUpdate =
          (existing.artist == null || existing.artist!.trim().isEmpty) &&
          (track.artist != null && track.artist!.trim().isNotEmpty);
      final bool needsArtworkUpdate =
          (existing.artworkUrl == null ||
              existing.artworkUrl!.trim().isEmpty) &&
          (track.artworkUrl != null && track.artworkUrl!.trim().isNotEmpty);

      if (needsSourceUpdate ||
          needsProviderUpdate ||
          promoteToLibrary ||
          needsArtistUpdate ||
          needsArtworkUpdate) {
        await (_db.update(
          _db.tracks,
        )..where(($TracksTable tbl) => tbl.id.equals(existing.id))).write(
          TracksCompanion(
            sourceProvider: Value<String?>(resolvedProvider),
            sourceUrl: Value<String?>(track.encryptedMediaUrl),
            inLibrary: promoteToLibrary
                ? const Value<bool>(true)
                : const Value<bool>.absent(),
            artist: needsArtistUpdate
                ? Value<String?>(track.artist?.trim())
                : const Value<String?>.absent(),
            artworkUrl: needsArtworkUpdate
                ? Value<String?>(track.artworkUrl?.trim())
                : const Value<String?>.absent(),
            durationMs: track.durationMs != null
                ? Value<int?>(track.durationMs)
                : const Value<int?>.absent(),
          ),
        );
        onMetadataChanged?.call(cloudType);
        return (_db.select(
          _db.tracks,
        )..where(($TracksTable tbl) => tbl.id.equals(existing.id))).getSingle();
      }
      return existing;
    }

    final Track inserted = await _db
        .into(_db.tracks)
        .insertReturning(
          TracksCompanion(
            cloudAccountId: Value<int>(cloudAccountId),
            cloudType: Value<CloudProviderType>(cloudType),
            remoteFileId: Value<String>(remoteId),
            title: Value<String>(track.title),
            artist: Value<String?>(track.artist),
            album: Value<String?>(track.album),
            durationMs: Value<int?>(track.durationMs),
            mimeType: const Value<String?>('audio/mp4'),
            sourceType: const Value<String>(TrackSourceTypes.online),
            sourceProvider: Value<String?>(resolvedProvider),
            sourceUrl: Value<String?>(track.encryptedMediaUrl),
            artworkUrl: Value<String?>(track.artworkUrl),
            inLibrary: Value<bool>(inLibrary),
          ),
        );
    onMetadataChanged?.call(cloudType);
    return inserted;
  }

  /// Replaces [existingTrack]'s stream descriptor in-place (preserving exact
  /// `PlaylistTracks` order) when the user swaps to an alternate source.
  Future<Track> swapTrackStream({
    required Track existingTrack,
    required OnlineTrackResult replacement,
  }) async {
    final String nextRemoteId = onlineRemoteFileId(replacement);
    final String nextProvider = OnlineSourceProviders.normalize(
      explicitProvider: replacement.providerId,
      remoteFileId: nextRemoteId,
      sourceUrl: replacement.encryptedMediaUrl,
    );

    final Track? conflict =
        await (_db.select(_db.tracks)
              ..where(
                ($TracksTable tbl) =>
                    tbl.cloudAccountId.equals(existingTrack.cloudAccountId) &
                    tbl.remoteFileId.equals(nextRemoteId) &
                    tbl.id.equals(existingTrack.id).not(),
              )
              ..limit(1))
            .getSingleOrNull();

    if (conflict != null) {
      await _db.transaction(() async {
        final List<PlaylistTrack> linkedRows =
            await (_db.select(_db.playlistTracks)..where(
                  ($PlaylistTracksTable tbl) =>
                      tbl.trackId.equals(existingTrack.id),
                ))
                .get();

        for (final PlaylistTrack row in linkedRows) {
          final PlaylistTrack? alreadyInPlaylist =
              await (_db.select(_db.playlistTracks)
                    ..where(
                      ($PlaylistTracksTable tbl) =>
                          tbl.playlistId.equals(row.playlistId) &
                          tbl.trackId.equals(conflict.id),
                    )
                    ..limit(1))
                  .getSingleOrNull();
          if (alreadyInPlaylist != null) {
            await (_db.delete(
              _db.playlistTracks,
            )..where(($PlaylistTracksTable tbl) => tbl.id.equals(row.id))).go();
          } else {
            await (_db.update(_db.playlistTracks)
                  ..where(($PlaylistTracksTable tbl) => tbl.id.equals(row.id)))
                .write(
                  PlaylistTracksCompanion(trackId: Value<int>(conflict.id)),
                );
          }
        }

        await (_db.update(
          _db.tracks,
        )..where(($TracksTable tbl) => tbl.id.equals(conflict.id))).write(
          TracksCompanion(
            sourceType: const Value<String>(TrackSourceTypes.online),
            sourceProvider: Value<String?>(nextProvider),
            sourceUrl: Value<String?>(replacement.encryptedMediaUrl),
            durationMs: replacement.durationMs != null
                ? Value<int?>(replacement.durationMs)
                : const Value<int?>.absent(),
            artworkUrl: (replacement.artworkUrl?.trim().isNotEmpty ?? false)
                ? Value<String?>(replacement.artworkUrl!.trim())
                : const Value<String?>.absent(),
          ),
        );
      });

      onMetadataChanged?.call(existingTrack.cloudType);
      return (_db.select(
        _db.tracks,
      )..where(($TracksTable tbl) => tbl.id.equals(conflict.id))).getSingle();
    }

    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(existingTrack.id))).write(
      TracksCompanion(
        remoteFileId: Value<String>(nextRemoteId),
        sourceType: const Value<String>(TrackSourceTypes.online),
        sourceProvider: Value<String?>(nextProvider),
        sourceUrl: Value<String?>(replacement.encryptedMediaUrl),
        durationMs: replacement.durationMs != null
            ? Value<int?>(replacement.durationMs)
            : const Value<int?>.absent(),
        artworkUrl: (replacement.artworkUrl?.trim().isNotEmpty ?? false)
            ? Value<String?>(replacement.artworkUrl!.trim())
            : const Value<String?>.absent(),
      ),
    );
    onMetadataChanged?.call(existingTrack.cloudType);
    return (_db.select(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(existingTrack.id)))
        .getSingle();
  }

  /// Extracts the audio-only stream from a YouTube link (without saving any
  /// persistent local audio files), streams it directly into the isolated
  /// `Flute Music` cloud folder, and stores the resulting `'cloud'` track
  /// in Drift [Tracks] so playback streams reliably from cloud storage.
  Future<Track> addYouTubeTrack({
    required int cloudAccountId,
    required CloudProviderType cloudType,
    required String rawUrl,
    void Function(String stage, double? progress)? onProgress,
  }) async {
    onProgress?.call('Fetching audio from YouTube...', null);
    final StreamLinkMetadata meta = await _streamLinks.fetchMetadataForUrl(
      rawUrl,
    );

    final String normalizedCandidateTitle = _normalizeSongTitle(meta.title);
    final List<Track> existingTracks = await getTracksForAccount(
      cloudAccountId,
    );
    for (final Track existing in existingTracks) {
      final bool matchesUrlOrId =
          existing.remoteFileId == meta.remoteId ||
          existing.sourceUrl == meta.canonicalUrl;
      final bool matchesTitle =
          normalizedCandidateTitle.isNotEmpty &&
          _normalizeSongTitle(existing.title) == normalizedCandidateTitle;
      if (matchesUrlOrId || matchesTitle) {
        throw StreamLinkException(
          '"${existing.title}" is already in your library.',
          code: 'duplicate_youtube_link',
        );
      }
    }

    final ResolvedAudioStream resolved = await _streamLinks.resolveAudioStream(
      sourceType: meta.sourceType,
      sourceUrl: meta.canonicalUrl,
      forceRefresh: true,
    );

    final String resolvedMimeType =
        resolved.contentType?.trim().isNotEmpty == true
        ? resolved.contentType!.trim()
        : (meta.mimeType ?? 'audio/mp4');
    final String extension = _extensionForAudioMimeType(resolvedMimeType);
    final String sanitizedBase = _sanitizeDriveFileName(meta.title);
    final String driveFileName = '$sanitizedBase$extension';

    final CloudStorageProvider provider = _registry.resolve(cloudType);
    final Stream<List<int>> Function(int start, int end)? baseByteFactory =
        resolved.byteStreamFactory;
    if (baseByteFactory == null) {
      throw const StreamLinkException(
        'Audio stream did not expose readable audio bytes.',
        code: 'unreadable_audio_stream',
        isUnavailable: true,
      );
    }

    onProgress?.call('Saving to Flute Drive...', 0.0);

    Uint8List? ramFallbackBytes;
    try {
      final int? declaredLength = resolved.contentLength;
      if (declaredLength != null && declaredLength > 0) {
        final CloudAudioFile uploaded = await provider.uploadAudioFile(
          CloudUploadRequest(
            fileName: driveFileName,
            mimeType: resolvedMimeType,
            fileSizeBytes: declaredLength,
            title: meta.title,
            durationMs: meta.durationMs,
            externalSourceUrl: meta.canonicalUrl,
            streamFactory: () => baseByteFactory(0, declaredLength),
          ),
          onProgress: onProgress == null
              ? null
              : (int bytesSent, int totalBytes) {
                  final double? fraction = totalBytes > 0
                      ? (bytesSent / totalBytes).clamp(0.0, 1.0)
                      : null;
                  onProgress('Saving to Flute Drive...', fraction);
                },
        );
        final Track saved = await _upsertTrack(
          cloudAccountId: cloudAccountId,
          file: uploaded,
        );
        onMetadataChanged?.call(cloudType);
        return saved;
      }

      // Edge-case RAM-only fallback when YouTube omitted contentLength;
      // guaranteed zero disk writes and wiped cleanly in finally.
      final BytesBuilder ramBuffer = BytesBuilder(copy: false);
      const int maxFallbackReadBytes = 100 * 1024 * 1024;
      await for (final List<int> chunk in baseByteFactory(
        0,
        maxFallbackReadBytes,
      )) {
        ramBuffer.add(chunk);
      }

      ramFallbackBytes = ramBuffer.takeBytes();
      final int bufferedLength = ramFallbackBytes.length;
      if (bufferedLength <= 0) {
        throw const StreamLinkException(
          'YouTube audio stream returned zero bytes.',
          code: 'empty_audio_stream',
          isUnavailable: true,
        );
      }

      final Uint8List bytesView = ramFallbackBytes;
      final CloudAudioFile uploaded = await provider.uploadAudioFile(
        CloudUploadRequest(
          fileName: driveFileName,
          mimeType: resolvedMimeType,
          fileSizeBytes: bufferedLength,
          title: meta.title,
          durationMs: meta.durationMs,
          externalSourceUrl: meta.canonicalUrl,
          streamFactory: () => Stream<List<int>>.value(bytesView),
        ),
        onProgress: onProgress == null
            ? null
            : (int bytesSent, int totalBytes) {
                final double? fraction = totalBytes > 0
                    ? (bytesSent / totalBytes).clamp(0.0, 1.0)
                    : null;
                onProgress('Saving to Flute Drive...', fraction);
              },
      );
      final Track saved = await _upsertTrack(
        cloudAccountId: cloudAccountId,
        file: uploaded,
      );
      onMetadataChanged?.call(cloudType);
      return saved;
    } finally {
      if (ramFallbackBytes != null) {
        ramFallbackBytes.fillRange(0, ramFallbackBytes.length, 0);
        ramFallbackBytes = null;
      }
    }
  }

  /// Deletes [tracks], removing remote cloud files only for `'cloud'` tracks
  /// and deleting `'youtube'` link tracks directly in Drift without hitting cloud
  /// APIs.
  Future<List<Track>> deleteTracks(List<Track> tracks) async {
    if (tracks.isEmpty) {
      return const <Track>[];
    }

    final List<Track> deleted = <Track>[];
    await _executor.runAll<Track, void>(
      items: tracks,
      ignoreItemErrors: false,
      task: (Track track) async {
        if (track.sourceType == TrackSourceTypes.cloud) {
          final CloudStorageProvider provider = _registry.resolve(
            track.cloudType,
          );
          try {
            await provider.deleteFile(track.remoteFileId);
          } on CloudStorageException catch (error) {
            final String code = (error.code ?? '').toLowerCase();
            if (code != 'gdrive_api_404' && code != 'file_not_found') {
              rethrow;
            }
          }
        }
        await (_db.delete(
          _db.tracks,
        )..where(($TracksTable tbl) => tbl.id.equals(track.id))).go();
        deleted.add(track);
      },
    );

    if (deleted.isNotEmpty) {
      onMetadataChanged?.call(deleted.first.cloudType);
    }
    return List<Track>.unmodifiable(deleted);
  }

  /// Toggles favorite status for [trackId] and returns the updated boolean.
  Future<bool> toggleFavorite(int trackId) async {
    final Track? track = await (_db.select(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).getSingleOrNull();
    if (track == null) {
      return false;
    }
    final bool next = !track.isFavorite;
    await (_db.update(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(trackId)))
        .write(TracksCompanion(isFavorite: Value<bool>(next)));
    onMetadataChanged?.call(track.cloudType);
    return next;
  }

  /// Records a playback start on [trackId] for Recently/Most Played playlists,
  /// skipped silently when [isPrivateSession] is true.
  Future<void> recordTrackPlayed(
    int trackId, {
    bool isPrivateSession = false,
  }) async {
    if (isPrivateSession) {
      return;
    }
    final Track? track = await (_db.select(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).getSingleOrNull();
    if (track == null) {
      return;
    }
    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).write(
      TracksCompanion(
        playCount: Value<int>(track.playCount + 1),
        lastPlayedAt: Value<DateTime?>(DateTime.now()),
      ),
    );
  }

  /// Returns `true` when [track] is currently snoozed (auto-skipped in mixes
  /// and shuffles for 30 days until [Track.snoozedUntil] passes).
  static bool isTrackSnoozed(Track track, {DateTime? now}) {
    final DateTime? until = track.snoozedUntil;
    if (until == null) {
      return false;
    }
    return until.isAfter(now ?? DateTime.now().toUtc());
  }

  /// Snoozes [trackId] for [duration] (default 30 days) so shuffles, Speed Dial,
  /// and auto-mixes skip it until expiry without deleting it.
  Future<void> snoozeTrack(
    int trackId, {
    Duration duration = const Duration(days: 30),
  }) async {
    final Track? track = await getTrackById(trackId);
    if (track == null) {
      return;
    }
    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).write(
      TracksCompanion(
        snoozedUntil: Value<DateTime?>(DateTime.now().toUtc().add(duration)),
      ),
    );
    onMetadataChanged?.call(track.cloudType);
  }

  /// Restores a previously snoozed track immediately.
  Future<void> unsnoozeTrack(int trackId) async {
    final Track? track = await getTrackById(trackId);
    if (track == null) {
      return;
    }
    await (_db.update(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(trackId)))
        .write(const TracksCompanion(snoozedUntil: Value<DateTime?>(null)));
    onMetadataChanged?.call(track.cloudType);
  }

  /// Watches tracks currently marked as snoozed for [cloudAccountId].
  Stream<List<Track>> watchSnoozedTracks(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.snoozedUntil.isNotNull(),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.desc(tbl.snoozedUntil),
          ]))
        .watch()
        .map(
          (List<Track> list) => list
              .where((Track t) => isTrackSnoozed(t))
              .toList(growable: false),
        );
  }

  /// Marks or unmarks [trackId] as `"Exclude from Taste"` so Ambient/Sleep
  /// tracks do not influence Top Artists, Wrapped, or Speed Dial.
  Future<void> setExcludedFromTaste(int trackId, bool excluded) async {
    final Track? track = await getTrackById(trackId);
    if (track == null) {
      return;
    }
    await (_db.update(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(trackId)))
        .write(TracksCompanion(excludedFromTaste: Value<bool>(excluded)));
    onMetadataChanged?.call(track.cloudType);
  }

  /// Persists the manual synced-lyrics nudge offset in milliseconds for
  /// [trackId] (`-0.5s` / `+0.5s` steps).
  Future<void> updateLyricsOffsetMs(int trackId, int offsetMs) async {
    final Track? track = await getTrackById(trackId);
    if (track == null) {
      return;
    }
    await (_db.update(_db.tracks)
          ..where(($TracksTable tbl) => tbl.id.equals(trackId)))
        .write(TracksCompanion(lyricsOffsetMs: Value<int>(offsetMs)));
    onMetadataChanged?.call(track.cloudType);
  }

  /// Updates clean metadata/artwork on a track (used by `"Fix Artwork & Tags"`).
  Future<Track?> updateTrackArtworkAndTags({
    required int trackId,
    String? title,
    String? artist,
    String? album,
    String? artworkUrl,
    bool markCustomTitle = true,
  }) async {
    final Track? existing = await getTrackById(trackId);
    if (existing == null) {
      return null;
    }
    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).write(
      TracksCompanion(
        title: title != null && title.trim().isNotEmpty
            ? Value<String>(title.trim())
            : const Value<String>.absent(),
        artist: artist != null && artist.trim().isNotEmpty
            ? Value<String?>(artist.trim())
            : const Value<String?>.absent(),
        album: album != null && album.trim().isNotEmpty
            ? Value<String?>(album.trim())
            : const Value<String?>.absent(),
        artworkUrl: artworkUrl != null && artworkUrl.trim().isNotEmpty
            ? Value<String?>(artworkUrl.trim())
            : const Value<String?>.absent(),
        hasCustomTitle:
            markCustomTitle && title != null && title.trim().isNotEmpty
            ? const Value<bool>(true)
            : const Value<bool>.absent(),
      ),
    );
    onMetadataChanged?.call(existing.cloudType);
    return getTrackById(trackId);
  }

  /// Watches a single [Track] by ID (or `null` if deleted).
  Stream<Track?> watchTrackById(int trackId) {
    return (_db.select(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).watchSingleOrNull();
  }

  /// Watches all favorited tracks for [cloudAccountId], sorted by title.
  Stream<List<Track>> watchFavoriteTracks(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.isFavorite.equals(true),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.asc(tbl.title),
          ]))
        .watch();
  }

  /// Watches recently played tracks for [cloudAccountId], excluding tracks
  /// currently snoozed or marked `excludedFromTaste` when [forRecommendations] is true.
  Stream<List<Track>> watchRecentlyPlayedTracks(
    int cloudAccountId, {
    int limit = 25,
    bool forRecommendations = false,
  }) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.lastPlayedAt.isNotNull() &
                (forRecommendations
                    ? tbl.excludedFromTaste.equals(false)
                    : const Constant<bool>(true)),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.desc(tbl.lastPlayedAt),
            ($TracksTable tbl) => OrderingTerm.desc(tbl.id),
          ])
          ..limit(limit))
        .watch()
        .map(
          (List<Track> list) => forRecommendations
              ? list
                    .where((Track t) => !isTrackSnoozed(t))
                    .toList(growable: false)
              : list,
        );
  }

  /// Watches most played tracks for [cloudAccountId].
  Stream<List<Track>> watchMostPlayedTracks(
    int cloudAccountId, {
    int limit = 25,
    bool forRecommendations = false,
  }) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.playCount.isBiggerThanValue(0) &
                (forRecommendations
                    ? tbl.excludedFromTaste.equals(false)
                    : const Constant<bool>(true)),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.desc(tbl.playCount),
            ($TracksTable tbl) => OrderingTerm.desc(tbl.lastPlayedAt),
          ])
          ..limit(limit))
        .watch()
        .map(
          (List<Track> list) => forRecommendations
              ? list
                    .where((Track t) => !isTrackSnoozed(t))
                    .toList(growable: false)
              : list,
        );
  }

  /// Removes a missing/deleted track from Drift by [cloudType] and
  /// [remoteFileId], cascading cleanup in `PlaylistTracks`.
  Future<int> deleteTrackByRemoteId({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) {
    return (_db.delete(_db.tracks)..where(
          ($TracksTable tbl) =>
              tbl.cloudType.equalsValue(cloudType) &
              tbl.remoteFileId.equals(remoteFileId),
        ))
        .go();
  }

  Future<void> _enrichMissingMetadata({
    required CloudStorageProvider provider,
    required int cloudAccountId,
    required List<CloudAudioFile> remoteFiles,
  }) async {
    if (remoteFiles.isEmpty) {
      return;
    }

    final Map<String, CloudAudioFile> remoteById = <String, CloudAudioFile>{
      for (final CloudAudioFile file in remoteFiles) file.remoteFileId: file,
    };
    final List<Track> storedTracks = await getTracksForAccount(cloudAccountId);
    final List<Track> candidates = storedTracks
        .where((Track track) {
          if (track.hasCustomTitle) {
            return false;
          }
          final bool titleLooksRaw =
              track.title.trim().isEmpty ||
              track.title == remoteById[track.remoteFileId]?.fileName ||
              track.title.contains('_') ||
              RegExp(r'^\d{1,3}\s*[-._]').hasMatch(track.title);
          return titleLooksRaw && remoteById.containsKey(track.remoteFileId);
        })
        .toList(growable: false);

    if (candidates.isEmpty) {
      return;
    }

    await _executor.runAll<Track, void>(
      items: candidates,
      task: (Track track) async {
        final CloudAudioFile remote = remoteById[track.remoteFileId]!;
        final Uint8List headerBytes = await provider.fetchHeaderBytes(
          track.remoteFileId,
          maxBytes: AudioTagParser.defaultHeaderBytes,
        );
        final ParsedAudioMetadata parsed = AudioTagParser.parse(
          headerBytes: headerBytes,
          fileName: remote.fileName,
          mimeType: remote.mimeType,
        );

        final String nextTitle = parsed.title.trim().isNotEmpty
            ? parsed.title
            : track.title;
        final String? nextArtist = (track.artist?.trim().isNotEmpty ?? false)
            ? track.artist
            : parsed.artist;
        final String? nextAlbum = (track.album?.trim().isNotEmpty ?? false)
            ? track.album
            : parsed.album;

        if (nextTitle != track.title ||
            nextArtist != track.artist ||
            nextAlbum != track.album) {
          await (_db.update(
            _db.tracks,
          )..where(($TracksTable tbl) => tbl.id.equals(track.id))).write(
            TracksCompanion(
              title: Value<String>(nextTitle),
              artist: Value<String?>(nextArtist),
              album: Value<String?>(nextAlbum),
            ),
          );
        }
      },
    );
  }

  /// Uploads one or more audio files strictly to the connected provider's
  /// isolated folder and persists their metadata in Drift [Tracks].
  Future<List<Track>> uploadAudioFiles({
    required int cloudAccountId,
    required CloudProviderType cloudType,
    required List<CloudUploadRequest> requests,
    void Function(MultiUploadProgress progress)? onProgress,
  }) async {
    final CloudStorageProvider provider = _registry.resolve(cloudType);
    final List<Track> savedTracks = <Track>[];

    for (int i = 0; i < requests.length; i++) {
      final CloudUploadRequest request = requests[i];
      final CloudAudioFile uploaded = await provider.uploadAudioFile(
        request,
        onProgress: onProgress == null
            ? null
            : (int bytesSent, int totalBytes) {
                onProgress(
                  MultiUploadProgress(
                    fileIndex: i,
                    totalFiles: requests.length,
                    fileName: request.fileName,
                    bytesSent: bytesSent,
                    totalBytes: totalBytes,
                  ),
                );
              },
      );
      final Track saved = await _upsertTrack(
        cloudAccountId: cloudAccountId,
        file: uploaded,
      );
      savedTracks.add(saved);
    }

    if (savedTracks.isNotEmpty) {
      onMetadataChanged?.call(cloudType);
    }

    return List<Track>.unmodifiable(savedTracks);
  }

  /// Imports user-picked local device audio files into Drift [Tracks] under
  /// Guest Mode (`sourceType = 'local'`, `inLibrary = true`) with optional
  /// lightweight metadata enrichment for messy filenames.
  Future<List<Track>> addLocalAudioFiles({
    required int cloudAccountId,
    required List<CloudUploadRequest> requests,
    Future<OnlineTrackResult?> Function(String cleanQuery)? metadataLookup,
  }) async {
    if (requests.isEmpty) {
      return const <Track>[];
    }
    final List<Track> savedTracks = <Track>[];
    for (final CloudUploadRequest request in requests) {
      final String localPath = request.sourceFilePath.trim();
      final String stableKey = localPath.isNotEmpty
          ? localPath
          : '${request.fileName}:${request.fileSizeBytes ?? 0}';
      final String remoteId = 'local:${_stableLocalHash(stableKey)}';

      final ParsedAudioMetadata parsedName = AudioTagParser.parseFromFileName(
        request.fileName,
      );
      String resolvedTitle = (request.title?.trim().isNotEmpty ?? false)
          ? request.title!.trim()
          : parsedName.title;
      String? resolvedArtist = request.artist?.trim().isNotEmpty == true
          ? request.artist!.trim()
          : parsedName.artist;
      String? resolvedAlbum = request.album?.trim().isNotEmpty == true
          ? request.album!.trim()
          : parsedName.album;
      String? resolvedArtwork;

      final bool needsEnrichment =
          resolvedArtist == null || _looksLikeMessyFilename(resolvedTitle);
      if (needsEnrichment && metadataLookup != null) {
        try {
          final String query =
              resolvedArtist != null && resolvedArtist.isNotEmpty
              ? '$resolvedTitle $resolvedArtist'
              : resolvedTitle;
          final OnlineTrackResult? match = await metadataLookup(query);
          if (match != null) {
            if (match.title.trim().isNotEmpty) {
              resolvedTitle = match.title.trim();
            }
            if ((match.artist?.trim().isNotEmpty ?? false) &&
                resolvedArtist == null) {
              resolvedArtist = match.artist!.trim();
            }
            if ((match.album?.trim().isNotEmpty ?? false) &&
                resolvedAlbum == null) {
              resolvedAlbum = match.album!.trim();
            }
            if (match.artworkUrl?.trim().isNotEmpty ?? false) {
              resolvedArtwork = match.artworkUrl!.trim();
            }
          }
        } catch (_) {
          // Local audio file addition must never fail if network lookup fails.
        }
      }

      final Track saved = await _db
          .into(_db.tracks)
          .insertReturning(
            TracksCompanion(
              cloudAccountId: Value<int>(cloudAccountId),
              cloudType: const Value<CloudProviderType>(
                CloudProviderType.localDevice,
              ),
              remoteFileId: Value<String>(remoteId),
              title: Value<String>(resolvedTitle),
              artist: Value<String?>(resolvedArtist),
              album: Value<String?>(resolvedAlbum),
              durationMs: Value<int?>(request.durationMs),
              mimeType: Value<String?>(request.mimeType),
              fileSizeBytes: Value<int?>(request.fileSizeBytes),
              sourceType: const Value<String>(TrackSourceTypes.local),
              sourceUrl: Value<String?>(
                localPath.isNotEmpty ? localPath : null,
              ),
              artworkUrl: Value<String?>(resolvedArtwork),
              inLibrary: const Value<bool>(true),
            ),
            onConflict: DoUpdate<$TracksTable, Track>(
              (_) => TracksCompanion(
                title: Value<String>(resolvedTitle),
                artist: Value<String?>(resolvedArtist),
                album: Value<String?>(resolvedAlbum),
                sourceUrl: Value<String?>(
                  localPath.isNotEmpty ? localPath : null,
                ),
                artworkUrl: resolvedArtwork != null
                    ? Value<String?>(resolvedArtwork)
                    : const Value<String?>.absent(),
                inLibrary: const Value<bool>(true),
              ),
              target: <Column<Object>>[
                _db.tracks.cloudAccountId,
                _db.tracks.remoteFileId,
              ],
            ),
          );
      savedTracks.add(saved);
    }
    return List<Track>.unmodifiable(savedTracks);
  }

  /// Merges existing Guest Mode playlists, favorites, pasted URLs, and online
  /// playlist tracks into [targetCloudAccountId] when upgrading to Google Cloud.
  Future<void> mergeGuestPlaylistsIntoCloudAccount({
    required int guestAccountId,
    required int targetCloudAccountId,
    required CloudProviderType targetCloudType,
  }) async {
    if (guestAccountId == targetCloudAccountId) {
      return;
    }
    final List<Track> guestTracks = await getAllAccountTracks(guestAccountId);
    final List<Track> targetTracks = await getAllAccountTracks(
      targetCloudAccountId,
    );
    final Map<String, Track> targetByRemoteId = <String, Track>{
      for (final Track t in targetTracks) t.remoteFileId: t,
    };

    await _db.transaction(() async {
      for (final Track guestTrack in guestTracks) {
        final Track? existing = targetByRemoteId[guestTrack.remoteFileId];
        if (existing == null) {
          final CloudProviderType nextCloudType =
              guestTrack.sourceType == TrackSourceTypes.local
              ? guestTrack.cloudType
              : targetCloudType;
          await (_db.update(
            _db.tracks,
          )..where(($TracksTable tbl) => tbl.id.equals(guestTrack.id))).write(
            TracksCompanion(
              cloudAccountId: Value<int>(targetCloudAccountId),
              cloudType: Value<CloudProviderType>(nextCloudType),
            ),
          );
          continue;
        }

        // Reassign any PlaylistTracks pointing at the duplicate Guest row cleanly.
        final List<PlaylistTrack> linked =
            await (_db.select(_db.playlistTracks)..where(
                  ($PlaylistTracksTable tbl) =>
                      tbl.trackId.equals(guestTrack.id),
                ))
                .get();
        for (final PlaylistTrack link in linked) {
          final PlaylistTrack? clash =
              await (_db.select(_db.playlistTracks)
                    ..where(
                      ($PlaylistTracksTable tbl) =>
                          tbl.playlistId.equals(link.playlistId) &
                          tbl.trackId.equals(existing.id),
                    )
                    ..limit(1))
                  .getSingleOrNull();
          if (clash != null) {
            await (_db.delete(_db.playlistTracks)
                  ..where(($PlaylistTracksTable tbl) => tbl.id.equals(link.id)))
                .go();
          } else {
            await (_db.update(_db.playlistTracks)
                  ..where(($PlaylistTracksTable tbl) => tbl.id.equals(link.id)))
                .write(
                  PlaylistTracksCompanion(trackId: Value<int>(existing.id)),
                );
          }
        }

        if (guestTrack.isFavorite && !existing.isFavorite) {
          await (_db.update(_db.tracks)
                ..where(($TracksTable tbl) => tbl.id.equals(existing.id)))
              .write(const TracksCompanion(isFavorite: Value<bool>(true)));
        }

        await (_db.delete(
          _db.tracks,
        )..where(($TracksTable tbl) => tbl.id.equals(guestTrack.id))).go();
      }

      await (_db.update(_db.cloudAccounts)
            ..where(($CloudAccountsTable tbl) => tbl.id.equals(guestAccountId)))
          .write(const CloudAccountsCompanion(isActive: Value<bool>(false)));
    });
  }

  /// Resolves an authenticated online stream source via [CloudProviderRegistry].
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) {
    return _registry.resolve(cloudType).getStreamSource(remoteFileId);
  }

  /// Resolves a fresh stream source for `'cloud'`, `'online'` (JioSaavn,
  /// YouTube Music/Video, or direct audio URLs resolved on demand for the
  /// active [AudioQualityMode]), or legacy `'youtube'` tracks right before
  /// playback.
  Future<CloudStreamSource> resolveTrackStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
    String sourceType = TrackSourceTypes.cloud,
    String? sourceProvider,
    String? sourceUrl,
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    bool forceRefresh = false,
    int retryStep = 0,
  }) async {
    if (sourceType == TrackSourceTypes.cloud) {
      return resolveStreamSource(
        cloudType: cloudType,
        remoteFileId: remoteFileId,
      );
    }

    final String trimmedUrl = sourceUrl?.trim() ?? '';
    if (sourceType == TrackSourceTypes.local) {
      if (trimmedUrl.isEmpty) {
        throw const CloudStorageException(
          'Local audio file path is missing for this track.',
          code: 'local_file_missing',
        );
      }
      return CloudStreamSource(
        streamUri: Uri.file(trimmedUrl),
        contentType: null,
      );
    }
    if (sourceType == TrackSourceTypes.online) {
      if (trimmedUrl.isEmpty) {
        throw const OnlineMusicException(
          'Missing stream descriptor for online track.',
          code: 'missing_online_url',
        );
      }
      final OnlineMusicProvider? provider = _onlineMusic;
      if (provider == null) {
        throw const OnlineMusicException(
          'Online music streaming provider is not configured.',
          code: 'online_provider_missing',
        );
      }
      final AudioQualityMode activeQuality = _qualityProvider();
      final TrackAwareOnlineStreamProvider? trackAwareProvider =
          provider is TrackAwareOnlineStreamProvider
          ? provider as TrackAwareOnlineStreamProvider
          : null;
      final String resolvedProvider = OnlineSourceProviders.normalize(
        explicitProvider: sourceProvider,
        remoteFileId: remoteFileId,
        sourceUrl: trimmedUrl,
      );
      final ResolvedAudioStream resolved;
      if (trackAwareProvider != null && (title?.trim().isNotEmpty ?? false)) {
        final String rawRemoteId = remoteFileId.startsWith('online:')
            ? remoteFileId.split(':').skip(2).join(':')
            : remoteFileId;
        resolved = await trackAwareProvider.resolvePlayableTrack(
          OnlineTrackResult(
            providerId: resolvedProvider,
            remoteId: rawRemoteId,
            title: title!.trim(),
            artist: artist,
            album: album,
            durationMs: durationMs,
            encryptedMediaUrl: trimmedUrl,
          ),
          activeQuality,
          retryStep: retryStep,
          forceRefresh: forceRefresh,
        );
      } else {
        resolved = await provider.resolvePlayableStream(
          trimmedUrl,
          activeQuality,
          sourceProvider: resolvedProvider,
          retryStep: retryStep,
          forceRefresh: forceRefresh,
        );
      }
      return CloudStreamSource(
        streamUri: resolved.streamUri,
        headers: resolved.headers,
        expiresAt: resolved.expiresAt,
        byteStreamFactory: resolved.byteStreamFactory,
        contentLength: resolved.contentLength,
        contentType: resolved.contentType ?? 'audio/mp4',
      );
    }

    if (trimmedUrl.isEmpty) {
      throw const StreamLinkException(
        'Missing source URL for stream link track.',
        code: 'missing_source_url',
        isUnavailable: true,
      );
    }

    final ResolvedAudioStream resolved = await _streamLinks.resolveAudioStream(
      sourceType: sourceType,
      sourceUrl: trimmedUrl,
      forceRefresh: forceRefresh,
    );
    return CloudStreamSource(
      streamUri: resolved.streamUri,
      headers: resolved.headers,
      expiresAt: resolved.expiresAt,
      byteStreamFactory: resolved.byteStreamFactory,
      contentLength: resolved.contentLength,
      contentType: resolved.contentType,
    );
  }

  /// Returns alternate source descriptors with their own catalog metadata.
  /// Playback verifies this metadata before binding a source to the queue.
  Future<List<PlayableTrack>> findVerifiedFallbackTracks(
    PlayableTrack track,
  ) async {
    final OnlineMusicProvider? provider = _onlineMusic;
    if (provider == null ||
        (track.sourceType != TrackSourceTypes.online &&
            track.sourceType != TrackSourceTypes.youtube)) {
      return const <PlayableTrack>[];
    }
    final String rawId = track.remoteFileId.startsWith('online:')
        ? track.remoteFileId.split(':').skip(2).join(':')
        : track.remoteFileId;
    final OnlineTrackResult seed = OnlineTrackResult(
      providerId: track.sourceType == TrackSourceTypes.youtube
          ? OnlineSourceProviders.youtube
          : track.effectiveSourceProvider,
      remoteId: rawId,
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationMs: track.durationMs,
      encryptedMediaUrl: track.sourceUrl ?? '',
    );
    final List<OnlineTrackResult> matches = await provider.findAlternateSources(
      seed,
      durationTolerance: const Duration(seconds: 35),
    );
    return matches
        .map(
          (OnlineTrackResult candidate) => PlayableTrack(
            trackId: track.trackId,
            cloudType: track.cloudType,
            remoteFileId: onlineRemoteFileId(candidate),
            title: candidate.title,
            artist: candidate.artist,
            album: candidate.album,
            durationMs: candidate.durationMs,
            sourceType: TrackSourceTypes.online,
            sourceProvider: candidate.providerId,
            sourceUrl: candidate.encryptedMediaUrl,
            artworkUrl: candidate.artworkUrl,
          ),
        )
        .toList(growable: false);
  }

  /// Returns the first verified alternate for callers needing a single result.
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) async {
    final List<PlayableTrack> matches = await findVerifiedFallbackTracks(track);
    return matches.isEmpty ? null : matches.first;
  }

  /// Watches Library Vault tracks for [cloudAccountId] (`inLibrary == true` —
  /// exclusively Google Drive files and user-pasted URLs), sorted by title.
  Stream<List<Track>> watchTracksForAccount(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.inLibrary.equals(true),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.asc(tbl.title),
          ]))
        .watch();
  }

  /// Fetches Library Vault tracks for [cloudAccountId] (`inLibrary == true`),
  /// sorted by title.
  Future<List<Track>> getTracksForAccount(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) =>
                tbl.cloudAccountId.equals(cloudAccountId) &
                tbl.inLibrary.equals(true),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.asc(tbl.title),
          ]))
        .get();
  }

  /// Watches all account tracks (both Library Vault and playlist-only tracks).
  Stream<List<Track>> watchAllAccountTracks(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) => tbl.cloudAccountId.equals(cloudAccountId),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.asc(tbl.title),
          ]))
        .watch();
  }

  /// Fetches all account tracks (both Library Vault and playlist-only tracks).
  Future<List<Track>> getAllAccountTracks(int cloudAccountId) {
    return (_db.select(_db.tracks)
          ..where(
            ($TracksTable tbl) => tbl.cloudAccountId.equals(cloudAccountId),
          )
          ..orderBy(<OrderingTerm Function($TracksTable)>[
            ($TracksTable tbl) => OrderingTerm.asc(tbl.title),
          ]))
        .get();
  }

  Future<Track> _upsertTrack({
    required int cloudAccountId,
    required CloudAudioFile file,
    bool preserveExistingTitle = false,
  }) {
    final TracksCompanion companion = TracksCompanion(
      cloudAccountId: Value<int>(cloudAccountId),
      cloudType: Value<CloudProviderType>(file.cloudType),
      remoteFileId: Value<String>(file.remoteFileId),
      title: Value<String>(file.title),
      artist: Value<String?>(file.artist),
      album: Value<String?>(file.album),
      durationMs: Value<int?>(file.durationMs),
      mimeType: Value<String?>(file.mimeType),
      fileSizeBytes: Value<int?>(file.fileSizeBytes),
      sourceType: const Value<String>(TrackSourceTypes.cloud),
      sourceUrl: Value<String?>(file.sourceUrl),
      inLibrary: const Value<bool>(true),
    );

    return _db
        .into(_db.tracks)
        .insertReturning(
          companion,
          onConflict: DoUpdate<$TracksTable, Track>(
            (_) => TracksCompanion(
              cloudType: Value<CloudProviderType>(file.cloudType),
              title: preserveExistingTitle
                  ? const Value<String>.absent()
                  : Value<String>(file.title),
              artist: Value<String?>(file.artist),
              album: Value<String?>(file.album),
              durationMs: Value<int?>(file.durationMs),
              mimeType: Value<String?>(file.mimeType),
              fileSizeBytes: Value<int?>(file.fileSizeBytes),
              sourceType: const Value<String>(TrackSourceTypes.cloud),
              sourceUrl: file.sourceUrl != null
                  ? Value<String?>(file.sourceUrl)
                  : const Value<String?>.absent(),
            ),
            target: <Column<Object>>[
              _db.tracks.cloudAccountId,
              _db.tracks.remoteFileId,
            ],
          ),
        );
  }

  /// Persists cached translated lyrics JSON on [trackId] cleanly in Drift.
  Future<void> updateTrackTranslatedLyricsCache({
    required int trackId,
    required String? cacheJson,
  }) async {
    await (_db.update(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.id.equals(trackId))).write(
      TracksCompanion(translatedLyricsCacheJson: Value<String?>(cacheJson)),
    );
  }

  String _extensionForAudioMimeType(String mimeType) {
    final String lower = mimeType.toLowerCase();
    if (lower.contains('webm')) {
      return '.webm';
    }
    if (lower.contains('opus')) {
      return '.opus';
    }
    if (lower.contains('ogg')) {
      return '.ogg';
    }
    if (lower.contains('mpeg') || lower.contains('mp3')) {
      return '.mp3';
    }
    return '.m4a';
  }

  String _sanitizeDriveFileName(String rawTitle) {
    final String cleaned = rawTitle
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'Flute Audio' : cleaned;
  }

  String _normalizeSongTitle(String raw) {
    return raw
        .toLowerCase()
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _stableLocalHash(String raw) {
    int hash = 0x811c9dc5;
    for (final int codeUnit in raw.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash.toRadixString(16);
  }

  bool _looksLikeMessyFilename(String title) {
    final String lower = title.toLowerCase();
    return title.contains('_') ||
        RegExp(r'\b(320|128|192|256)\s*kbps\b').hasMatch(lower) ||
        RegExp(r'\b(pagalworld|djpunjab|mrjatt|official|mp3)\b')
            .hasMatch(lower);
  }
}
