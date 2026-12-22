import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../cloud_providers/cloud_models.dart';
import '../../cloud_providers/cloud_provider_registry.dart';
import '../../cloud_providers/cloud_storage_provider.dart';
import '../../online_music/online_music_models.dart';
import '../../stream_links/stream_link_models.dart';
import '../config/app_config.dart';
import 'app_database.dart';

/// Lightweight summary of a playlist paired with its current track count.
@immutable
class PlaylistSummary {
  /// Creates a [PlaylistSummary].
  const PlaylistSummary({
    required this.playlist,
    required this.trackCount,
    this.previewTracks = const <Track>[],
  });

  final Playlist playlist;
  final int trackCount;
  final List<Track> previewTracks;

  /// Up to 4 non-empty HTTPS cover artwork URLs from ordered tracks in this
  /// playlist, used to compose the 2x2 cover collage thumbnail.
  List<String> get previewArtworkUrls {
    final List<String> urls = <String>[];
    for (final Track t in previewTracks) {
      final String? raw = t.artworkUrl?.trim();
      if (raw != null && raw.isNotEmpty) {
        urls.add(raw);
        if (urls.length >= 4) {
          break;
        }
      }
    }
    return List<String>.unmodifiable(urls);
  }
}

/// Per-playlist sort options persisted in Drift & `playlists.json`.
abstract final class PlaylistSortModes {
  static const String custom = 'custom';
  static const String recent = 'recent';
  static const String title = 'title';
  static const String artist = 'artist';
  static const String mostPlayed = 'most_played';

  static String label(String mode) {
    return switch (mode) {
      recent => 'Recently Added',
      title => 'Title (A–Z)',
      artist => 'Artist (A–Z)',
      mostPlayed => 'Most Played',
      _ => 'Custom Order',
    };
  }
}

/// Full playlist metadata together with its ordered visible [Track] list and
/// optional hidden tracks inside that playlist.
@immutable
class PlaylistDetail {
  /// Creates a [PlaylistDetail].
  const PlaylistDetail({
    required this.playlist,
    required this.tracks,
    this.hiddenTracks = const <Track>[],
  });

  final Playlist playlist;
  final List<Track> tracks;
  final List<Track> hiddenTracks;
}

/// `0ms` in-memory lookup index of tracks currently saved in **Liked Songs** or
/// any **Playlist** for instant green `✓` badge rendering in Search.
@immutable
class SavedCollectionIndex {
  /// Creates a [SavedCollectionIndex].
  const SavedCollectionIndex({
    required this.remoteIds,
    required this.titleArtistKeys,
  });

  static const SavedCollectionIndex empty = SavedCollectionIndex(
    remoteIds: <String>{},
    titleArtistKeys: <String>{},
  );

  final Set<String> remoteIds;
  final Set<String> titleArtistKeys;

  /// Normalizes a `title|artist` key for fast fuzzy matching across providers.
  static String normalizeKey(String title, [String? artist]) {
    final String cleanTitle = title.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9]'),
      '',
    );
    final String primaryArtist = (artist ?? '')
        .split(',')
        .first
        .replaceAll(' - Topic', '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
    return '$cleanTitle|$primaryArtist';
  }

  /// Returns `true` when [remoteId] or normalized [title] + [artist] exists in
  /// Liked Songs or any Playlist.
  bool containsTrack({
    required String remoteId,
    required String title,
    String? artist,
  }) {
    if (remoteIds.contains(remoteId)) {
      return true;
    }
    final String key = normalizeKey(title, artist);
    if (titleArtistKeys.contains(key)) {
      return true;
    }
    return false;
  }
}

/// Summary returned after restoring `playlists.json` from cloud storage.
@immutable
class PlaylistRestoreResult {
  /// Creates a [PlaylistRestoreResult].
  const PlaylistRestoreResult({
    required this.playlistsRestored,
    required this.tracksLinked,
    required this.skippedMissingTracks,
  });

  final int playlistsRestored;
  final int tracksLinked;
  final int skippedMissingTracks;
}

/// Repository managing Drift [Playlists] and [PlaylistTracks] plus lightweight
/// `playlists.json` backup/restore (playlists, favorites, custom titles, and
/// play stats) strictly inside the connected cloud folder.
class PlaylistRepository {
  /// Creates a [PlaylistRepository].
  const PlaylistRepository({
    required AppDatabase database,
    required this._registry,
    this.onPlaylistsChanged,
  }) : _db = database;

  static const int _backupSchemaVersion = 5;
  static const int maxPinnedPlaylists = 4;

  final AppDatabase _db;
  final CloudProviderRegistry _registry;

  /// Optional callback invoked when playlists or their ordered tracks change
  /// so an automatic debounced `playlists.json` backup runs in the background.
  final void Function(CloudProviderType cloudType)? onPlaylistsChanged;

  void _notifyPlaylistsChanged() {
    onPlaylistsChanged?.call(CloudProviderType.googleDrive);
  }

  /// Watches all playlists along with their track counts and ordered track
  /// previews (for 2x2 cover art collages), ordered by most recently updated.
  Stream<List<PlaylistSummary>> watchPlaylists() {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.playlists).join(<Join<HasResultSet, dynamic>>[
          leftOuterJoin(
            _db.playlistTracks,
            _db.playlistTracks.playlistId.equalsExp(_db.playlists.id),
          ),
          leftOuterJoin(
            _db.tracks,
            _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
          ),
        ])..orderBy(<OrderingTerm>[
          OrderingTerm.desc(_db.playlists.isPinned),
          OrderingTerm.desc(_db.playlists.pinnedAt),
          OrderingTerm.desc(_db.playlists.updatedAt),
          OrderingTerm.asc(_db.playlists.name),
          OrderingTerm.asc(_db.playlistTracks.sortOrder),
          OrderingTerm.asc(_db.playlistTracks.id),
        ]);

    return query.watch().map(_mapPlaylistSummaries);
  }

  /// Fetches all playlists with their track counts and ordered track previews.
  Future<List<PlaylistSummary>> getPlaylists() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.playlists).join(<Join<HasResultSet, dynamic>>[
          leftOuterJoin(
            _db.playlistTracks,
            _db.playlistTracks.playlistId.equalsExp(_db.playlists.id),
          ),
          leftOuterJoin(
            _db.tracks,
            _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
          ),
        ])..orderBy(<OrderingTerm>[
          OrderingTerm.desc(_db.playlists.isPinned),
          OrderingTerm.desc(_db.playlists.pinnedAt),
          OrderingTerm.desc(_db.playlists.updatedAt),
          OrderingTerm.asc(_db.playlists.name),
          OrderingTerm.asc(_db.playlistTracks.sortOrder),
          OrderingTerm.asc(_db.playlistTracks.id),
        ]);

    final List<TypedResult> rows = await query.get();
    return _mapPlaylistSummaries(rows);
  }

  /// Watches a single playlist and its ordered visible & hidden [Track]s.
  Stream<PlaylistDetail?> watchPlaylistDetail(int playlistId) {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.playlists).join(<Join<HasResultSet, dynamic>>[
            leftOuterJoin(
              _db.playlistTracks,
              _db.playlistTracks.playlistId.equalsExp(_db.playlists.id),
            ),
            leftOuterJoin(
              _db.tracks,
              _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
            ),
            leftOuterJoin(
              _db.playlistHiddenTracks,
              _db.playlistHiddenTracks.playlistId.equalsExp(_db.playlists.id) &
                  _db.playlistHiddenTracks.trackId.equalsExp(
                    _db.playlistTracks.trackId,
                  ),
            ),
          ])
          ..where(_db.playlists.id.equals(playlistId))
          ..orderBy(<OrderingTerm>[
            OrderingTerm.asc(_db.playlistTracks.sortOrder),
            OrderingTerm.asc(_db.playlistTracks.id),
          ]);

    return query.watch().map(_mapPlaylistDetail);
  }

  /// Fetches a single playlist and its ordered visible & hidden [Track]s, or `null` if missing.
  Future<PlaylistDetail?> getPlaylistDetail(int playlistId) async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.playlists).join(<Join<HasResultSet, dynamic>>[
            leftOuterJoin(
              _db.playlistTracks,
              _db.playlistTracks.playlistId.equalsExp(_db.playlists.id),
            ),
            leftOuterJoin(
              _db.tracks,
              _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
            ),
            leftOuterJoin(
              _db.playlistHiddenTracks,
              _db.playlistHiddenTracks.playlistId.equalsExp(_db.playlists.id) &
                  _db.playlistHiddenTracks.trackId.equalsExp(
                    _db.playlistTracks.trackId,
                  ),
            ),
          ])
          ..where(_db.playlists.id.equals(playlistId))
          ..orderBy(<OrderingTerm>[
            OrderingTerm.asc(_db.playlistTracks.sortOrder),
            OrderingTerm.asc(_db.playlistTracks.id),
          ]);

    final List<TypedResult> rows = await query.get();
    return _mapPlaylistDetail(rows);
  }

  /// Sets or clears a custom cover image file path on [playlistId].
  Future<void> setPlaylistCustomCover({
    required int playlistId,
    String? coverPath,
  }) async {
    await (_db.update(
      _db.playlists,
    )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
      PlaylistsCompanion(
        customCoverPath: Value<String?>(
          coverPath?.trim().isNotEmpty == true ? coverPath!.trim() : null,
        ),
        updatedAt: Value<DateTime>(DateTime.now()),
      ),
    );
    _notifyPlaylistsChanged();
  }

  /// Persists the active per-playlist sort mode (`custom`, `recent`, `title`,
  /// `artist`, `most_played`).
  Future<void> setPlaylistSortMode({
    required int playlistId,
    required String sortMode,
  }) async {
    await (_db.update(
      _db.playlists,
    )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
      PlaylistsCompanion(
        sortMode: Value<String>(sortMode),
        sortMostPlayed: Value<bool>(sortMode == PlaylistSortModes.mostPlayed),
        updatedAt: Value<DateTime>(DateTime.now()),
      ),
    );
    _notifyPlaylistsChanged();
  }

  /// Toggles per-playlist **Sort by Most Played** ranking without destroying
  /// the underlying custom `sortOrder` weights.
  Future<void> setPlaylistSortMostPlayed({
    required int playlistId,
    required bool enabled,
  }) async {
    await (_db.update(
      _db.playlists,
    )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
      PlaylistsCompanion(
        sortMostPlayed: Value<bool>(enabled),
        sortMode: Value<String>(
          enabled ? PlaylistSortModes.mostPlayed : PlaylistSortModes.custom,
        ),
        updatedAt: Value<DateTime>(DateTime.now()),
      ),
    );
    _notifyPlaylistsChanged();
  }

  /// Saves per-playlist Smart Resume coordinates ([trackRemoteFileId] +
  /// [positionMs]) cleanly so returning to this playlist resumes seamlessly.
  Future<void> savePlaylistResumeState({
    required int playlistId,
    required String? trackRemoteFileId,
    required int positionMs,
  }) async {
    await (_db.update(
      _db.playlists,
    )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
      PlaylistsCompanion(
        lastPlayedTrackId: Value<String?>(trackRemoteFileId),
        lastPlayedPositionMs: Value<int?>(positionMs < 0 ? 0 : positionMs),
      ),
    );
  }

  /// Hides [trackId] inside [playlistId] so playback skips it without deleting
  /// it from the playlist or Library.
  Future<void> hideTrackInPlaylist({
    required int playlistId,
    required int trackId,
  }) async {
    await _db
        .into(_db.playlistHiddenTracks)
        .insert(
          PlaylistHiddenTracksCompanion(
            playlistId: Value<int>(playlistId),
            trackId: Value<int>(trackId),
          ),
          mode: InsertMode.insertOrIgnore,
        );
    await _touchPlaylistUpdatedAt(playlistId);
    _notifyPlaylistsChanged();
  }

  /// Restores a hidden [trackId] inside [playlistId].
  Future<void> unhideTrackInPlaylist({
    required int playlistId,
    required int trackId,
  }) async {
    await (_db.delete(_db.playlistHiddenTracks)..where(
          ($PlaylistHiddenTracksTable tbl) =>
              tbl.playlistId.equals(playlistId) & tbl.trackId.equals(trackId),
        ))
        .go();
    await _touchPlaylistUpdatedAt(playlistId);
    _notifyPlaylistsChanged();
  }

  /// Creates a new playlist and returns the inserted row.
  Future<Playlist> createPlaylist({
    required String name,
    String? description,
  }) async {
    final String trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Playlist name cannot be empty.');
    }
    final DateTime now = DateTime.now();
    final Playlist created = await _db
        .into(_db.playlists)
        .insertReturning(
          PlaylistsCompanion(
            name: Value<String>(trimmedName),
            description: Value<String?>(description?.trim()),
            createdAt: Value<DateTime>(now),
            updatedAt: Value<DateTime>(now),
          ),
        );
    _notifyPlaylistsChanged();
    return created;
  }

  /// Renames an existing playlist and optionally updates its description.
  Future<void> renamePlaylist({
    required int playlistId,
    required String name,
    String? description,
  }) async {
    final String trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Playlist name cannot be empty.');
    }
    await (_db.update(
      _db.playlists,
    )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
      PlaylistsCompanion(
        name: Value<String>(trimmedName),
        description: description == null
            ? const Value<String?>.absent()
            : Value<String?>(description.trim()),
        updatedAt: Value<DateTime>(DateTime.now()),
      ),
    );
    _notifyPlaylistsChanged();
  }

  /// Deletes a playlist and cascades its [PlaylistTracks] entries.
  Future<void> deletePlaylist(int playlistId) async {
    await _db.transaction(() async {
      await (_db.delete(_db.playlistTracks)..where(
            ($PlaylistTracksTable tbl) => tbl.playlistId.equals(playlistId),
          ))
          .go();
      await (_db.delete(_db.playlistHiddenTracks)..where(
            ($PlaylistHiddenTracksTable tbl) =>
                tbl.playlistId.equals(playlistId),
          ))
          .go();
      await (_db.delete(
        _db.playlists,
      )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).go();
    });
    _notifyPlaylistsChanged();
  }

  /// Pins or unpins [playlistId] (enforcing a maximum of [maxPinnedPlaylists]
  /// pinned playlists at a time). Returns the updated `isPinned` state.
  Future<bool> togglePinPlaylist(int playlistId) async {
    bool nextPinned = false;
    await _db.transaction(() async {
      final Playlist? current =
          await (_db.select(_db.playlists)
                ..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))
                ..limit(1))
              .getSingleOrNull();
      if (current == null) {
        return;
      }
      if (current.isPinned) {
        nextPinned = false;
        await (_db.update(
          _db.playlists,
        )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
          const PlaylistsCompanion(
            isPinned: Value<bool>(false),
            pinnedAt: Value<DateTime?>(null),
          ),
        );
      } else {
        final List<Playlist> pinned = await (_db.select(
          _db.playlists,
        )..where(($PlaylistsTable tbl) => tbl.isPinned.equals(true))).get();
        if (pinned.length >= maxPinnedPlaylists) {
          throw StateError('You can pin up to $maxPinnedPlaylists playlists.');
        }
        nextPinned = true;
        await (_db.update(
          _db.playlists,
        )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
          PlaylistsCompanion(
            isPinned: const Value<bool>(true),
            pinnedAt: Value<DateTime?>(DateTime.now()),
          ),
        );
      }
    });
    _notifyPlaylistsChanged();
    return nextPinned;
  }

  /// Watches all tracks saved in **Liked Songs** (`isFavorite == true`) or any
  /// Playlist for [cloudAccountId] as an instant `0ms` lookup [SavedCollectionIndex].
  Stream<SavedCollectionIndex> watchSavedCollectionIndex(int cloudAccountId) {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        _db.select(_db.tracks).join(<Join<HasResultSet, dynamic>>[
          leftOuterJoin(
            _db.playlistTracks,
            _db.playlistTracks.trackId.equalsExp(_db.tracks.id),
          ),
        ])..where(
          _db.tracks.cloudAccountId.equals(cloudAccountId) &
              (_db.tracks.isFavorite.equals(true) |
                  _db.playlistTracks.id.isNotNull()),
        );

    return query.watch().map((List<TypedResult> rows) {
      final Set<String> remoteIds = <String>{};
      final Set<String> titleArtistKeys = <String>{};
      for (final TypedResult row in rows) {
        final Track t = row.readTable(_db.tracks);
        remoteIds.add(t.remoteFileId);
        titleArtistKeys.add(
          SavedCollectionIndex.normalizeKey(t.title, t.artist),
        );
      }
      return SavedCollectionIndex(
        remoteIds: Set<String>.unmodifiable(remoteIds),
        titleArtistKeys: Set<String>.unmodifiable(titleArtistKeys),
      );
    });
  }

  /// Watches the set of playlist IDs containing a track matched by [trackId]
  /// or [remoteFileId] so Now Playing's `+` / `✓` button updates reactively.
  Stream<Set<int>> watchPlaylistIdsForTrack({
    int? trackId,
    String? remoteFileId,
  }) {
    final JoinedSelectStatement<HasResultSet, dynamic>? query =
        _buildPlaylistIdsForTrackQuery(
          trackId: trackId,
          remoteFileId: remoteFileId,
        );
    if (query == null) {
      return Stream<Set<int>>.value(const <int>{});
    }
    return query.watch().map((List<TypedResult> rows) {
      return rows
          .map(
            (TypedResult row) => row.readTable(_db.playlistTracks).playlistId,
          )
          .toSet();
    });
  }

  /// Fetches the set of playlist IDs containing a track matched by [trackId]
  /// or [remoteFileId] cleanly as a one-shot Future.
  Future<Set<int>> getPlaylistIdsForTrack({
    int? trackId,
    String? remoteFileId,
  }) async {
    final JoinedSelectStatement<HasResultSet, dynamic>? query =
        _buildPlaylistIdsForTrackQuery(
          trackId: trackId,
          remoteFileId: remoteFileId,
        );
    if (query == null) {
      return const <int>{};
    }
    final List<TypedResult> rows = await query.get();
    return rows
        .map((TypedResult row) => row.readTable(_db.playlistTracks).playlistId)
        .toSet();
  }

  JoinedSelectStatement<HasResultSet, dynamic>? _buildPlaylistIdsForTrackQuery({
    int? trackId,
    String? remoteFileId,
  }) {
    final String cleanRemote = remoteFileId?.trim() ?? '';
    if ((trackId == null || trackId <= 0) && cleanRemote.isEmpty) {
      return null;
    }
    final JoinedSelectStatement<HasResultSet, dynamic> query = _db
        .select(_db.playlistTracks)
        .join(<Join<HasResultSet, dynamic>>[
          innerJoin(
            _db.tracks,
            _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
          ),
        ]);
    if (trackId != null && trackId > 0 && cleanRemote.isNotEmpty) {
      query.where(
        _db.playlistTracks.trackId.equals(trackId) |
            _db.tracks.remoteFileId.equals(cleanRemote),
      );
    } else if (trackId != null && trackId > 0) {
      query.where(_db.playlistTracks.trackId.equals(trackId));
    } else {
      query.where(_db.tracks.remoteFileId.equals(cleanRemote));
    }
    return query;
  }

  /// Adds [trackId] to [playlistId] at the end of its order (no-op if already present).
  Future<void> addTrackToPlaylist({
    required int playlistId,
    required int trackId,
  }) async {
    bool modified = false;
    await _db.transaction(() async {
      final List<PlaylistTrack> existing =
          await (_db.select(_db.playlistTracks)
                ..where(
                  ($PlaylistTracksTable tbl) =>
                      tbl.playlistId.equals(playlistId),
                )
                ..orderBy(<OrderingTerm Function($PlaylistTracksTable)>[
                  ($PlaylistTracksTable tbl) =>
                      OrderingTerm.desc(tbl.sortOrder),
                ]))
              .get();

      if (existing.any((PlaylistTrack item) => item.trackId == trackId)) {
        return;
      }

      final int nextOrder = existing.isEmpty ? 0 : existing.first.sortOrder + 1;

      await _db
          .into(_db.playlistTracks)
          .insert(
            PlaylistTracksCompanion(
              playlistId: Value<int>(playlistId),
              trackId: Value<int>(trackId),
              sortOrder: Value<int>(nextOrder),
            ),
            mode: InsertMode.insertOrIgnore,
          );

      await _touchPlaylistUpdatedAt(playlistId);
      modified = true;
    });
    if (modified) {
      _notifyPlaylistsChanged();
    }
  }

  /// Removes [trackId] from [playlistId] and compacts remaining `sortOrder` values.
  Future<void> removeTrackFromPlaylist({
    required int playlistId,
    required int trackId,
  }) async {
    await _db.transaction(() async {
      await (_db.delete(_db.playlistTracks)..where(
            ($PlaylistTracksTable tbl) =>
                tbl.playlistId.equals(playlistId) & tbl.trackId.equals(trackId),
          ))
          .go();

      await _compactSortOrder(playlistId);
      await _touchPlaylistUpdatedAt(playlistId);
    });
    _notifyPlaylistsChanged();
  }

  /// Removes multiple [trackIds] from [playlistId] in a single transaction,
  /// compacts sort ordering, and triggers a single cloud backup notification.
  Future<void> removeTracksFromPlaylist({
    required int playlistId,
    required List<int> trackIds,
  }) async {
    if (trackIds.isEmpty) {
      return;
    }
    await _db.transaction(() async {
      await (_db.delete(_db.playlistTracks)..where(
            ($PlaylistTracksTable tbl) =>
                tbl.playlistId.equals(playlistId) & tbl.trackId.isIn(trackIds),
          ))
          .go();

      await _compactSortOrder(playlistId);
      await _touchPlaylistUpdatedAt(playlistId);
    });
    _notifyPlaylistsChanged();
  }

  /// Reorders a track inside [playlistId] from [oldIndex] to target [newIndex].
  Future<void> reorderPlaylistTracks({
    required int playlistId,
    required int oldIndex,
    required int newIndex,
  }) async {
    bool modified = false;
    await _db.transaction(() async {
      final List<PlaylistTrack> items =
          await (_db.select(_db.playlistTracks)
                ..where(
                  ($PlaylistTracksTable tbl) =>
                      tbl.playlistId.equals(playlistId),
                )
                ..orderBy(<OrderingTerm Function($PlaylistTracksTable)>[
                  ($PlaylistTracksTable tbl) => OrderingTerm.asc(tbl.sortOrder),
                  ($PlaylistTracksTable tbl) => OrderingTerm.asc(tbl.id),
                ]))
              .get();

      if (oldIndex < 0 ||
          oldIndex >= items.length ||
          newIndex < 0 ||
          newIndex >= items.length ||
          oldIndex == newIndex) {
        return;
      }

      final PlaylistTrack moved = items.removeAt(oldIndex);
      items.insert(newIndex, moved);

      for (int i = 0; i < items.length; i++) {
        await (_db.update(_db.playlistTracks)
              ..where(($PlaylistTracksTable tbl) => tbl.id.equals(items[i].id)))
            .write(PlaylistTracksCompanion(sortOrder: Value<int>(i)));
      }

      // Preserve the freshly arranged custom order by disabling Most Played sort.
      await (_db.update(
        _db.playlists,
      )..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId))).write(
        PlaylistsCompanion(
          sortMode: const Value<String>(PlaylistSortModes.custom),
          sortMostPlayed: const Value<bool>(false),
          updatedAt: Value<DateTime>(DateTime.now()),
        ),
      );
      modified = true;
    });
    if (modified) {
      _notifyPlaylistsChanged();
    }
  }

  /// Serializes all local playlists, favorites, custom titles, and play stats
  /// into `playlists.json` format.
  Future<String> exportPlaylistsJson() async {
    final List<PlaylistSummary> summaries = await getPlaylists();
    final List<Map<String, Object?>> serializedPlaylists =
        <Map<String, Object?>>[];

    for (final PlaylistSummary summary in summaries) {
      final PlaylistDetail? detail = await getPlaylistDetail(
        summary.playlist.id,
      );
      if (detail == null) {
        continue;
      }
      final List<Track> allOrdered = <Track>[
        ...detail.tracks,
        ...detail.hiddenTracks,
      ];
      final List<Map<String, Object?>> serializedTracks =
          <Map<String, Object?>>[];
      for (int i = 0; i < allOrdered.length; i++) {
        final Track track = allOrdered[i];
        serializedTracks.add(<String, Object?>{
          'cloudType': track.cloudType.storageKey,
          'remoteFileId': track.remoteFileId,
          'title': track.title,
          'artist': track.artist,
          'artworkUrl': track.artworkUrl,
          'sourceType': track.sourceType,
          'sourceProvider': track.sourceProvider,
          'sourceUrl': track.sourceUrl,
          'sortOrder': i,
        });
      }

      serializedPlaylists.add(<String, Object?>{
        'name': detail.playlist.name,
        'description': detail.playlist.description,
        'isPinned': detail.playlist.isPinned,
        'pinnedAt': detail.playlist.pinnedAt?.toUtc().toIso8601String(),
        'sortMode': detail.playlist.sortMode,
        'sortMostPlayed': detail.playlist.sortMostPlayed,
        'lastPlayedTrackId': detail.playlist.lastPlayedTrackId,
        'lastPlayedPositionMs': detail.playlist.lastPlayedPositionMs,
        'hiddenRemoteIds': detail.hiddenTracks
            .map((Track t) => t.remoteFileId)
            .toList(growable: false),
        'tracks': serializedTracks,
      });
    }

    final List<Track> allTracks = await _db.select(_db.tracks).get();
    final List<Map<String, Object?>> favorites = <Map<String, Object?>>[];
    final List<Map<String, Object?>> trackMetadata = <Map<String, Object?>>[];

    for (final Track track in allTracks) {
      if (track.isFavorite) {
        favorites.add(<String, Object?>{
          'cloudType': track.cloudType.storageKey,
          'remoteFileId': track.remoteFileId,
        });
      }
      if (track.hasCustomTitle ||
          track.playCount > 0 ||
          track.lastPlayedAt != null ||
          track.isFavorite ||
          track.excludedFromTaste ||
          track.lyricsOffsetMs != 0 ||
          track.snoozedUntil != null ||
          track.sourceType != TrackSourceTypes.cloud) {
        trackMetadata.add(<String, Object?>{
          'cloudType': track.cloudType.storageKey,
          'remoteFileId': track.remoteFileId,
          'title': track.title,
          'artist': track.artist,
          'artworkUrl': track.artworkUrl,
          'durationMs': track.durationMs,
          'mimeType': track.mimeType,
          'sourceType': track.sourceType,
          'sourceProvider': track.sourceProvider,
          'sourceUrl': track.sourceUrl,
          'inLibrary': track.inLibrary,
          'hasCustomTitle': track.hasCustomTitle,
          'isFavorite': track.isFavorite,
          'playCount': track.playCount,
          'lastPlayedAt': track.lastPlayedAt?.toUtc().toIso8601String(),
          'excludedFromTaste': track.excludedFromTaste,
          'lyricsOffsetMs': track.lyricsOffsetMs,
          'snoozedUntil': track.snoozedUntil?.toUtc().toIso8601String(),
        });
      }
    }

    return jsonEncode(<String, Object?>{
      'schemaVersion': _backupSchemaVersion,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'playlists': serializedPlaylists,
      'favorites': favorites,
      'trackMetadata': trackMetadata,
    });
  }

  /// Backs up all playlists, favorites, and play stats as `playlists.json` in
  /// [cloudType]'s locked folder.
  /// Backs up all playlists, favorites, custom titles, and play stats as
  /// `playlists.json` in [cloudType]'s locked folder (no-op in Guest Mode).
  Future<void> backupPlaylistsToCloud(CloudProviderType cloudType) async {
    if (!cloudType.isCloud) {
      return;
    }
    final CloudStorageProvider provider = _registry.resolve(cloudType);
    final String jsonContent = await exportPlaylistsJson();
    await provider.saveMetadataFile(
      fileName: AppConfig.playlistsBackupFileName,
      jsonContent: jsonContent,
    );
  }

  /// Exports a portable JSON backup (`flute_backup.json`) for Guest Mode or
  /// manual user backup.
  Future<String> exportBackupJson() => exportPlaylistsJson();

  /// Restores playlists, favorites, custom titles, and play stats from
  /// `playlists.json` (or legacy `flute_backup.json` / `airloop_backup.json`)
  /// stored in [cloudType]'s locked folder.
  Future<PlaylistRestoreResult> restorePlaylistsFromCloud({
    required CloudProviderType cloudType,
    required int cloudAccountId,
  }) async {
    if (!cloudType.isCloud) {
      return const PlaylistRestoreResult(
        playlistsRestored: 0,
        tracksLinked: 0,
        skippedMissingTracks: 0,
      );
    }
    final CloudStorageProvider provider = _registry.resolve(cloudType);
    String? rawJson = await provider.loadMetadataFile(
      fileName: AppConfig.playlistsBackupFileName,
    );
    bool restoredFromLegacyFile = false;
    if (rawJson == null || rawJson.trim().isEmpty) {
      for (final String fallbackName in const <String>[
        AppConfig.guestBackupFileName,
        'airloop_backup.json',
      ]) {
        final String? candidate = await provider.loadMetadataFile(
          fileName: fallbackName,
        );
        if (candidate != null && candidate.trim().isNotEmpty) {
          rawJson = candidate;
          restoredFromLegacyFile = true;
          break;
        }
      }
    }
    if (rawJson == null || rawJson.trim().isEmpty) {
      return const PlaylistRestoreResult(
        playlistsRestored: 0,
        tracksLinked: 0,
        skippedMissingTracks: 0,
      );
    }

    final PlaylistRestoreResult result = await importBackupJson(
      rawJson,
      cloudAccountId: cloudAccountId,
      targetCloudType: cloudType,
    );
    if (restoredFromLegacyFile &&
        (result.playlistsRestored > 0 || result.tracksLinked > 0)) {
      try {
        await backupPlaylistsToCloud(cloudType);
      } catch (_) {
        // Best-effort upgrade of legacy backup filename to playlists.json.
      }
    }
    return result;
  }

  /// Imports a raw JSON backup (`playlists.json` or `flute_backup.json`)
  /// into [cloudAccountId], optionally normalizing provider keys to
  /// [targetCloudType] when restoring Guest backups or upgrading to cloud.
  Future<PlaylistRestoreResult> importBackupJson(
    String rawJson, {
    required int cloudAccountId,
    CloudProviderType? targetCloudType,
  }) async {
    if (rawJson.trim().isEmpty) {
      return const PlaylistRestoreResult(
        playlistsRestored: 0,
        tracksLinked: 0,
        skippedMissingTracks: 0,
      );
    }

    final Object? decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw const CloudStorageException(
        'Invalid backup JSON format.',
        code: 'invalid_playlists_backup',
      );
    }

    final List<Track> accountTracks =
        await (_db.select(_db.tracks)..where(
              ($TracksTable tbl) => tbl.cloudAccountId.equals(cloudAccountId),
            ))
            .get();
    final Map<String, Track> trackByKey = <String, Track>{
      for (final Track track in accountTracks)
        '${track.cloudType.storageKey}:${track.remoteFileId}': track,
    };
    final Map<String, Track> trackByRemoteId = <String, Track>{
      for (final Track track in accountTracks) track.remoteFileId: track,
    };

    int playlistsRestored = 0;
    int tracksLinked = 0;
    int skippedMissingTracks = 0;

    await _db.transaction(() async {
      // Restore trackMetadata (custom titles, favorites, playCount, lastPlayedAt)
      final Object? trackMetaRaw = decoded['trackMetadata'];
      if (trackMetaRaw is List<dynamic>) {
        for (final Map<String, dynamic> meta
            in trackMetaRaw.whereType<Map<String, dynamic>>()) {
          final String? cloudKey = meta['cloudType'] as String?;
          final String? remoteId = meta['remoteFileId'] as String?;
          if (cloudKey == null || remoteId == null) {
            continue;
          }

          final String sourceType =
              (meta['sourceType'] as String?) ?? TrackSourceTypes.cloud;
          final String? sourceProvider = meta['sourceProvider'] as String?;
          final String? sourceUrl = meta['sourceUrl'] as String?;
          final String? artist = meta['artist'] as String?;
          final String? artworkUrl = meta['artworkUrl'] as String?;
          final bool hasCustomTitle =
              (meta['hasCustomTitle'] as bool?) ?? false;
          final bool? metaInLibrary = meta['inLibrary'] as bool?;
          final String? customTitle = meta['title'] as String?;
          final bool isFavorite = (meta['isFavorite'] as bool?) ?? false;
          final int remotePlayCount = (meta['playCount'] as num?)?.toInt() ?? 0;
          final DateTime? remotePlayedAt = meta['lastPlayedAt'] is String
              ? DateTime.tryParse(meta['lastPlayedAt'] as String)
              : null;
          final bool excludedFromTaste =
              (meta['excludedFromTaste'] as bool?) ?? false;
          final int lyricsOffsetMs =
              (meta['lyricsOffsetMs'] as num?)?.toInt() ?? 0;
          final DateTime? snoozedUntil = meta['snoozedUntil'] is String
              ? DateTime.tryParse(meta['snoozedUntil'] as String)
              : null;

          Track? local =
              trackByKey['$cloudKey:$remoteId'] ?? trackByRemoteId[remoteId];
          if (local == null &&
              sourceType != TrackSourceTypes.cloud &&
              sourceUrl != null &&
              sourceUrl.trim().isNotEmpty) {
            final int? durationMs = (meta['durationMs'] as num?)?.toInt();
            final String? mimeType = meta['mimeType'] as String?;
            final String restoredTitle =
                (customTitle != null && customTitle.trim().isNotEmpty)
                ? customTitle.trim()
                : (sourceType == TrackSourceTypes.online
                      ? 'Online Audio'
                      : (sourceType == TrackSourceTypes.local
                            ? 'Local Track'
                            : 'YouTube Audio'));
            final String? normalizedProvider =
                sourceType == TrackSourceTypes.online
                ? OnlineSourceProviders.normalize(
                    explicitProvider: sourceProvider,
                    remoteFileId: remoteId,
                    sourceUrl: sourceUrl,
                  )
                : sourceProvider;
            final bool restoredInLibrary =
                metaInLibrary ??
                (sourceType == TrackSourceTypes.local ||
                    sourceType != TrackSourceTypes.online ||
                    normalizedProvider == OnlineSourceProviders.directUrl);
            final CloudProviderType effectiveCloudType =
                (targetCloudType != null &&
                    sourceType != TrackSourceTypes.local)
                ? targetCloudType
                : CloudProviderType.fromStorageKey(cloudKey);
            local = await _db
                .into(_db.tracks)
                .insertReturning(
                  TracksCompanion(
                    cloudAccountId: Value<int>(cloudAccountId),
                    cloudType: Value<CloudProviderType>(effectiveCloudType),
                    remoteFileId: Value<String>(remoteId),
                    title: Value<String>(restoredTitle),
                    artist: Value<String?>(artist),
                    durationMs: Value<int?>(durationMs),
                    mimeType: Value<String?>(mimeType),
                    sourceType: Value<String>(sourceType),
                    sourceProvider: Value<String?>(normalizedProvider),
                    sourceUrl: Value<String?>(sourceUrl.trim()),
                    artworkUrl: Value<String?>(artworkUrl),
                    inLibrary: Value<bool>(restoredInLibrary),
                    hasCustomTitle: Value<bool>(hasCustomTitle),
                    isFavorite: Value<bool>(isFavorite),
                    playCount: Value<int>(remotePlayCount),
                    lastPlayedAt: Value<DateTime?>(remotePlayedAt?.toLocal()),
                    excludedFromTaste: Value<bool>(excludedFromTaste),
                    lyricsOffsetMs: Value<int>(lyricsOffsetMs),
                    snoozedUntil: Value<DateTime?>(snoozedUntil?.toUtc()),
                  ),
                );
            trackByKey['${effectiveCloudType.storageKey}:$remoteId'] = local;
            trackByKey['$cloudKey:$remoteId'] = local;
            trackByRemoteId[remoteId] = local;
            continue;
          }
          if (local == null) {
            continue;
          }

          await (_db.update(
            _db.tracks,
          )..where(($TracksTable tbl) => tbl.id.equals(local!.id))).write(
            TracksCompanion(
              title:
                  (hasCustomTitle &&
                      customTitle != null &&
                      customTitle.trim().isNotEmpty)
                  ? Value<String>(customTitle.trim())
                  : const Value<String>.absent(),
              hasCustomTitle: hasCustomTitle
                  ? const Value<bool>(true)
                  : const Value<bool>.absent(),
              artist:
                  (artist != null &&
                      artist.trim().isNotEmpty &&
                      (local.artist == null || local.artist!.trim().isEmpty))
                  ? Value<String?>(artist.trim())
                  : const Value<String?>.absent(),
              sourceProvider:
                  (sourceProvider != null &&
                      sourceProvider.trim().isNotEmpty &&
                      (local.sourceProvider == null ||
                          local.sourceProvider!.trim().isEmpty))
                  ? Value<String?>(sourceProvider.trim())
                  : const Value<String?>.absent(),
              artworkUrl:
                  (artworkUrl != null &&
                      artworkUrl.trim().isNotEmpty &&
                      (local.artworkUrl == null ||
                          local.artworkUrl!.trim().isEmpty))
                  ? Value<String?>(artworkUrl.trim())
                  : const Value<String?>.absent(),
              inLibrary: (metaInLibrary == true && !local.inLibrary)
                  ? const Value<bool>(true)
                  : const Value<bool>.absent(),
              isFavorite: isFavorite
                  ? const Value<bool>(true)
                  : const Value<bool>.absent(),
              playCount: remotePlayCount > local.playCount
                  ? Value<int>(remotePlayCount)
                  : const Value<int>.absent(),
              lastPlayedAt:
                  remotePlayedAt != null &&
                      (local.lastPlayedAt == null ||
                          remotePlayedAt.isAfter(local.lastPlayedAt!))
                  ? Value<DateTime?>(remotePlayedAt.toLocal())
                  : const Value<DateTime?>.absent(),
              excludedFromTaste: excludedFromTaste
                  ? const Value<bool>(true)
                  : const Value<bool>.absent(),
              lyricsOffsetMs: lyricsOffsetMs != 0 && local.lyricsOffsetMs == 0
                  ? Value<int>(lyricsOffsetMs)
                  : const Value<int>.absent(),
              snoozedUntil: snoozedUntil != null && local.snoozedUntil == null
                  ? Value<DateTime?>(snoozedUntil.toUtc())
                  : const Value<DateTime?>.absent(),
            ),
          );
        }
      }

      // Restore standalone favorites list if present
      final Object? favoritesRaw = decoded['favorites'];
      if (favoritesRaw is List<dynamic>) {
        for (final Map<String, dynamic> fav
            in favoritesRaw.whereType<Map<String, dynamic>>()) {
          final String? cloudKey = fav['cloudType'] as String?;
          final String? remoteId = fav['remoteFileId'] as String?;
          if (cloudKey == null || remoteId == null) {
            continue;
          }
          final Track? local =
              trackByKey['$cloudKey:$remoteId'] ?? trackByRemoteId[remoteId];
          if (local != null && !local.isFavorite) {
            await (_db.update(_db.tracks)
                  ..where(($TracksTable tbl) => tbl.id.equals(local.id)))
                .write(const TracksCompanion(isFavorite: Value<bool>(true)));
          }
        }
      }

      final Object? playlistsRaw = decoded['playlists'];
      if (playlistsRaw is! List<dynamic>) {
        return;
      }

      final List<Playlist> existingPlaylists = await _db
          .select(_db.playlists)
          .get();
      final Map<String, Playlist> existingByName = <String, Playlist>{
        for (final Playlist p in existingPlaylists) p.name: p,
      };

      for (final Object? entry in playlistsRaw) {
        if (entry is! Map<String, dynamic>) {
          continue;
        }
        final String? name = entry['name'] as String?;
        if (name == null || name.trim().isEmpty) {
          continue;
        }
        final String trimmedName = name.trim();
        final String? description = entry['description'] as String?;
        final bool remotePinned = (entry['isPinned'] as bool?) ?? false;
        final DateTime? remotePinnedAt = entry['pinnedAt'] is String
            ? DateTime.tryParse(entry['pinnedAt'] as String)
            : null;
        final String remoteSortMode =
            (entry['sortMode'] as String?) ?? PlaylistSortModes.custom;
        final bool remoteSortMostPlayed =
            (entry['sortMostPlayed'] as bool?) ??
            (remoteSortMode == PlaylistSortModes.mostPlayed);
        final String? remoteLastTrackId = entry['lastPlayedTrackId'] as String?;
        final int? remoteLastPosMs = (entry['lastPlayedPositionMs'] as num?)
            ?.toInt();
        final Set<String> hiddenRemoteIds = <String>{
          if (entry['hiddenRemoteIds'] is List<dynamic>)
            ...(entry['hiddenRemoteIds'] as List<dynamic>).whereType<String>(),
        };

        Playlist? target = existingByName[trimmedName];
        if (target == null) {
          final int currentPinnedCount = existingPlaylists
              .where((Playlist item) => item.isPinned)
              .length;
          final bool allowPin =
              remotePinned && currentPinnedCount < maxPinnedPlaylists;
          final DateTime now = DateTime.now();
          target = await _db
              .into(_db.playlists)
              .insertReturning(
                PlaylistsCompanion(
                  name: Value<String>(trimmedName),
                  description: Value<String?>(description),
                  isPinned: Value<bool>(allowPin),
                  pinnedAt: Value<DateTime?>(
                    allowPin ? (remotePinnedAt?.toLocal() ?? now) : null,
                  ),
                  sortMode: Value<String>(remoteSortMode),
                  sortMostPlayed: Value<bool>(remoteSortMostPlayed),
                  lastPlayedTrackId: Value<String?>(remoteLastTrackId),
                  lastPlayedPositionMs: Value<int?>(remoteLastPosMs),
                  createdAt: Value<DateTime>(now),
                  updatedAt: Value<DateTime>(now),
                ),
              );
          existingPlaylists.add(target);
          existingByName[trimmedName] = target;
          playlistsRestored += 1;
        } else if (remotePinned && !target.isPinned) {
          final int currentPinnedCount = existingPlaylists
              .where((Playlist item) => item.isPinned)
              .length;
          if (currentPinnedCount < maxPinnedPlaylists) {
            final DateTime pinnedTime =
                remotePinnedAt?.toLocal() ?? DateTime.now();
            await (_db.update(
              _db.playlists,
            )..where(($PlaylistsTable tbl) => tbl.id.equals(target!.id))).write(
              PlaylistsCompanion(
                isPinned: const Value<bool>(true),
                pinnedAt: Value<DateTime?>(pinnedTime),
              ),
            );
          }
        }

        final Object? tracksRaw = entry['tracks'];
        if (tracksRaw is! List<dynamic>) {
          continue;
        }

        final List<Map<String, dynamic>> sortedRemoteTracks =
            tracksRaw.whereType<Map<String, dynamic>>().toList(growable: false)
              ..sort((Map<String, dynamic> a, Map<String, dynamic> b) {
                final int ao = (a['sortOrder'] as num?)?.toInt() ?? 0;
                final int bo = (b['sortOrder'] as num?)?.toInt() ?? 0;
                return ao.compareTo(bo);
              });

        for (int i = 0; i < sortedRemoteTracks.length; i++) {
          final Map<String, dynamic> tMap = sortedRemoteTracks[i];
          final String? remoteFileId = tMap['remoteFileId'] as String?;
          final String? cloudKey = tMap['cloudType'] as String?;
          if (remoteFileId == null || cloudKey == null) {
            continue;
          }

          Track? matched =
              trackByKey['$cloudKey:$remoteFileId'] ??
              trackByRemoteId[remoteFileId];
          if (matched == null) {
            final String? tSourceType = tMap['sourceType'] as String?;
            final String? tSourceUrl = tMap['sourceUrl'] as String?;
            if (tSourceType != null &&
                tSourceType != TrackSourceTypes.cloud &&
                tSourceUrl != null &&
                tSourceUrl.trim().isNotEmpty) {
              final String? tTitle = tMap['title'] as String?;
              final String? tArtist = tMap['artist'] as String?;
              final String? tArtworkUrl = tMap['artworkUrl'] as String?;
              final String? tSourceProvider = tMap['sourceProvider'] as String?;
              final String? normalizedProvider =
                  tSourceType == TrackSourceTypes.online
                  ? OnlineSourceProviders.normalize(
                      explicitProvider: tSourceProvider,
                      remoteFileId: remoteFileId,
                      sourceUrl: tSourceUrl,
                    )
                  : tSourceProvider;
              final bool restoredInLibrary =
                  tSourceType == TrackSourceTypes.local ||
                  tSourceType != TrackSourceTypes.online ||
                  normalizedProvider == OnlineSourceProviders.directUrl;
              final CloudProviderType effectiveCloudType =
                  (targetCloudType != null &&
                      tSourceType != TrackSourceTypes.local)
                  ? targetCloudType
                  : CloudProviderType.fromStorageKey(cloudKey);
              matched = await _db
                  .into(_db.tracks)
                  .insertReturning(
                    TracksCompanion(
                      cloudAccountId: Value<int>(cloudAccountId),
                      cloudType: Value<CloudProviderType>(effectiveCloudType),
                      remoteFileId: Value<String>(remoteFileId),
                      title: Value<String>(
                        tTitle != null && tTitle.trim().isNotEmpty
                            ? tTitle.trim()
                            : (tSourceType == TrackSourceTypes.online
                                  ? 'Online Audio'
                                  : 'YouTube Audio'),
                      ),
                      artist: Value<String?>(tArtist),
                      sourceType: Value<String>(tSourceType),
                      sourceProvider: Value<String?>(normalizedProvider),
                      sourceUrl: Value<String?>(tSourceUrl.trim()),
                      artworkUrl: Value<String?>(tArtworkUrl),
                      inLibrary: Value<bool>(restoredInLibrary),
                    ),
                  );
              trackByKey['${effectiveCloudType.storageKey}:$remoteFileId'] =
                  matched;
              trackByKey['$cloudKey:$remoteFileId'] = matched;
              trackByRemoteId[remoteFileId] = matched;
            }
          }
          if (matched == null) {
            skippedMissingTracks += 1;
            continue;
          }

          final int inserted = await _db
              .into(_db.playlistTracks)
              .insert(
                PlaylistTracksCompanion(
                  playlistId: Value<int>(target.id),
                  trackId: Value<int>(matched.id),
                  sortOrder: Value<int>(i),
                ),
                mode: InsertMode.insertOrIgnore,
              );
          if (inserted > 0) {
            tracksLinked += 1;
          }
          if (hiddenRemoteIds.contains(remoteFileId)) {
            await _db
                .into(_db.playlistHiddenTracks)
                .insert(
                  PlaylistHiddenTracksCompanion(
                    playlistId: Value<int>(target.id),
                    trackId: Value<int>(matched.id),
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
          }
        }
      }
    });

    return PlaylistRestoreResult(
      playlistsRestored: playlistsRestored,
      tracksLinked: tracksLinked,
      skippedMissingTracks: skippedMissingTracks,
    );
  }

  List<PlaylistSummary> _mapPlaylistSummaries(List<TypedResult> rows) {
    final Map<int, Playlist> playlistsById = <int, Playlist>{};
    final Map<int, int> countsById = <int, int>{};
    final Map<int, List<Track>> tracksById = <int, List<Track>>{};

    for (final TypedResult row in rows) {
      final Playlist playlist = row.readTable(_db.playlists);
      playlistsById.putIfAbsent(playlist.id, () => playlist);
      final PlaylistTrack? link = row.readTableOrNull(_db.playlistTracks);
      countsById[playlist.id] =
          (countsById[playlist.id] ?? 0) + (link != null ? 1 : 0);
      final Track? track = row.readTableOrNull(_db.tracks);
      if (track != null) {
        (tracksById[playlist.id] ??= <Track>[]).add(track);
      }
    }

    return playlistsById.values
        .map(
          (Playlist playlist) => PlaylistSummary(
            playlist: playlist,
            trackCount: countsById[playlist.id] ?? 0,
            previewTracks: List<Track>.unmodifiable(
              tracksById[playlist.id] ?? const <Track>[],
            ),
          ),
        )
        .toList(growable: false);
  }

  PlaylistDetail? _mapPlaylistDetail(List<TypedResult> rows) {
    if (rows.isEmpty) {
      return null;
    }
    final Playlist playlist = rows.first.readTable(_db.playlists);
    final List<({Track track, DateTime? addedAt, int sortOrder})>
    visibleEntries = <({Track track, DateTime? addedAt, int sortOrder})>[];
    final List<Track> hiddenTracks = <Track>[];
    for (final TypedResult row in rows) {
      final Track? track = row.readTableOrNull(_db.tracks);
      if (track == null) {
        continue;
      }
      final PlaylistHiddenTrack? hidden = row.readTableOrNull(
        _db.playlistHiddenTracks,
      );
      if (hidden != null) {
        hiddenTracks.add(track);
      } else {
        final PlaylistTrack? link = row.readTableOrNull(_db.playlistTracks);
        visibleEntries.add((
          track: track,
          addedAt: link?.addedAt,
          sortOrder: link?.sortOrder ?? 0,
        ));
      }
    }

    if (playlist.sortMostPlayed ||
        playlist.sortMode == PlaylistSortModes.mostPlayed) {
      visibleEntries.sort((a, b) {
        final int cmp = b.track.playCount.compareTo(a.track.playCount);
        return cmp != 0 ? cmp : a.sortOrder.compareTo(b.sortOrder);
      });
    } else {
      switch (playlist.sortMode) {
        case PlaylistSortModes.recent:
          visibleEntries.sort((a, b) {
            final DateTime aTime = a.addedAt ?? a.track.addedAt;
            final DateTime bTime = b.addedAt ?? b.track.addedAt;
            return bTime.compareTo(aTime);
          });
        case PlaylistSortModes.title:
          visibleEntries.sort(
            (a, b) => a.track.title.toLowerCase().compareTo(
              b.track.title.toLowerCase(),
            ),
          );
        case PlaylistSortModes.artist:
          visibleEntries.sort((a, b) {
            final String aa = (a.track.artist ?? 'zzz').toLowerCase();
            final String ba = (b.track.artist ?? 'zzz').toLowerCase();
            final int cmp = aa.compareTo(ba);
            return cmp != 0
                ? cmp
                : a.track.title.toLowerCase().compareTo(
                    b.track.title.toLowerCase(),
                  );
          });
        case PlaylistSortModes.mostPlayed:
          visibleEntries.sort((a, b) {
            final int cmp = b.track.playCount.compareTo(a.track.playCount);
            return cmp != 0 ? cmp : a.sortOrder.compareTo(b.sortOrder);
          });
        default:
          break;
      }
    }

    return PlaylistDetail(
      playlist: playlist,
      tracks: List<Track>.unmodifiable(visibleEntries.map((e) => e.track)),
      hiddenTracks: List<Track>.unmodifiable(hiddenTracks),
    );
  }

  Future<void> _compactSortOrder(int playlistId) async {
    final List<PlaylistTrack> remaining =
        await (_db.select(_db.playlistTracks)
              ..where(
                ($PlaylistTracksTable tbl) => tbl.playlistId.equals(playlistId),
              )
              ..orderBy(<OrderingTerm Function($PlaylistTracksTable)>[
                ($PlaylistTracksTable tbl) => OrderingTerm.asc(tbl.sortOrder),
                ($PlaylistTracksTable tbl) => OrderingTerm.asc(tbl.id),
              ]))
            .get();

    for (int i = 0; i < remaining.length; i++) {
      if (remaining[i].sortOrder != i) {
        await (_db.update(_db.playlistTracks)..where(
              ($PlaylistTracksTable tbl) => tbl.id.equals(remaining[i].id),
            ))
            .write(PlaylistTracksCompanion(sortOrder: Value<int>(i)));
      }
    }
  }

  /// Creates a playlist named [name] populated with [tracks] in order and
  /// notifies [onPlaylistsChanged] for automatic `playlists.json` backup.
  Future<Playlist> createPlaylistWithTracks({
    required String name,
    String? description,
    required List<Track> tracks,
    CloudProviderType? cloudType,
  }) async {
    final String trimmed = name.trim().isEmpty
        ? 'Imported Playlist'
        : name.trim();
    final DateTime now = DateTime.now();
    final Playlist created = await _db
        .into(_db.playlists)
        .insertReturning(
          PlaylistsCompanion(
            name: Value<String>(trimmed),
            description: Value<String?>(description?.trim()),
            createdAt: Value<DateTime>(now),
            updatedAt: Value<DateTime>(now),
          ),
        );

    if (tracks.isNotEmpty) {
      const int batchSize = 400;
      for (int start = 0; start < tracks.length; start += batchSize) {
        final int end = (start + batchSize).clamp(0, tracks.length);
        await _db.transaction(() async {
          await _db.batch((Batch batch) {
            for (int i = start; i < end; i++) {
              batch.insert(
                _db.playlistTracks,
                PlaylistTracksCompanion(
                  playlistId: Value<int>(created.id),
                  trackId: Value<int>(tracks[i].id),
                  sortOrder: Value<int>(i),
                ),
                mode: InsertMode.insertOrIgnore,
              );
            }
          });
        });
      }
    }

    final CloudProviderType? backupCloudType =
        cloudType ?? (tracks.isNotEmpty ? tracks.first.cloudType : null);
    if (backupCloudType != null) {
      onPlaylistsChanged?.call(backupCloudType);
    } else {
      _notifyPlaylistsChanged();
    }
    return created;
  }

  /// Deduplicates entries inside [playlistId] (matching normalized
  /// `remoteFileId` or `SavedCollectionIndex.normalizeKey(title, artist)` and
  /// preserving the highest-play-count / earliest row), optionally refreshes
  /// missing metadata/artwork via [healOnlineTrack], recompacts sort order,
  /// and notifies listeners.
  Future<({int duplicatesRemoved, int streamsHealed})>
  cleanDuplicatesAndHealStreams({
    required int playlistId,
    Future<
      ({
        String? title,
        String? artist,
        String? artworkUrl,
        String? sourceProvider,
        String? sourceUrl,
        int? durationMs,
      })?
    >
    Function(Track track)?
    healOnlineTrack,
  }) async {
    final List<TypedResult> rows =
        await (_db.select(_db.playlistTracks).join(
                <Join<HasResultSet, dynamic>>[
                  innerJoin(
                    _db.tracks,
                    _db.tracks.id.equalsExp(_db.playlistTracks.trackId),
                  ),
                ],
              )
              ..where(_db.playlistTracks.playlistId.equals(playlistId))
              ..orderBy(<OrderingTerm>[
                OrderingTerm.asc(_db.playlistTracks.sortOrder),
                OrderingTerm.asc(_db.playlistTracks.id),
              ]))
            .get();

    final Map<String, ({int joinId, Track track, int order})> keptByKey =
        <String, ({int joinId, Track track, int order})>{};
    final List<int> duplicateJoinIds = <int>[];
    final List<Track> keptTracks = <Track>[];

    for (final TypedResult row in rows) {
      final PlaylistTrack pt = row.readTable(_db.playlistTracks);
      final Track t = row.readTable(_db.tracks);
      final String titleArtistKey = SavedCollectionIndex.normalizeKey(
        t.title,
        t.artist,
      );
      final String primaryKey =
          titleArtistKey.isNotEmpty && titleArtistKey != '::'
          ? titleArtistKey
          : 'remote::${t.remoteFileId.toLowerCase()}';

      final existing = keptByKey[primaryKey];
      if (existing == null) {
        keptByKey[primaryKey] = (joinId: pt.id, track: t, order: pt.sortOrder);
      } else {
        final bool nextWins = t.playCount > existing.track.playCount;
        if (nextWins) {
          duplicateJoinIds.add(existing.joinId);
          keptByKey[primaryKey] = (
            joinId: pt.id,
            track: t,
            order: pt.sortOrder,
          );
        } else {
          duplicateJoinIds.add(pt.id);
        }
      }
    }

    for (final entry in keptByKey.values) {
      keptTracks.add(entry.track);
    }

    if (duplicateJoinIds.isNotEmpty) {
      await (_db.delete(
            _db.playlistTracks,
          )..where(($PlaylistTracksTable tbl) => tbl.id.isIn(duplicateJoinIds)))
          .go();
      await _compactSortOrder(playlistId);
    }

    int streamsHealed = 0;
    if (healOnlineTrack != null) {
      for (final Track t in keptTracks) {
        if (t.sourceType != TrackSourceTypes.online) {
          continue;
        }
        final bool needsHeal =
            (t.artworkUrl?.trim().isEmpty ?? true) ||
            (t.sourceUrl?.trim().isEmpty ?? true) ||
            (t.artist?.trim().isEmpty ?? true);
        if (!needsHeal) {
          continue;
        }
        try {
          final healed = await healOnlineTrack(t);
          if (healed == null) {
            continue;
          }
          await (_db.update(
            _db.tracks,
          )..where(($TracksTable tbl) => tbl.id.equals(t.id))).write(
            TracksCompanion(
              title: healed.title != null && healed.title!.trim().isNotEmpty
                  ? Value<String>(healed.title!.trim())
                  : const Value<String>.absent(),
              artist: healed.artist != null && healed.artist!.trim().isNotEmpty
                  ? Value<String?>(healed.artist!.trim())
                  : const Value<String?>.absent(),
              artworkUrl:
                  healed.artworkUrl != null &&
                      healed.artworkUrl!.trim().isNotEmpty
                  ? Value<String?>(healed.artworkUrl!.trim())
                  : const Value<String?>.absent(),
              sourceProvider: healed.sourceProvider != null
                  ? Value<String?>(healed.sourceProvider)
                  : const Value<String?>.absent(),
              sourceUrl: healed.sourceUrl != null
                  ? Value<String?>(healed.sourceUrl)
                  : const Value<String?>.absent(),
              durationMs: healed.durationMs != null
                  ? Value<int?>(healed.durationMs)
                  : const Value<int?>.absent(),
            ),
          );
          streamsHealed += 1;
        } catch (_) {
          // Skip unresolvable tracks safely without breaking heal loop.
        }
      }
    }

    if (duplicateJoinIds.isNotEmpty || streamsHealed > 0) {
      await _touchPlaylistUpdatedAt(playlistId);
      _notifyPlaylistsChanged();
    }

    return (
      duplicatesRemoved: duplicateJoinIds.length,
      streamsHealed: streamsHealed,
    );
  }

  Future<void> _touchPlaylistUpdatedAt(int playlistId) async {
    await (_db.update(_db.playlists)
          ..where(($PlaylistsTable tbl) => tbl.id.equals(playlistId)))
        .write(PlaylistsCompanion(updatedAt: Value<DateTime>(DateTime.now())));
  }
}
