import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../audio/playable_track.dart';
import '../../audio/queue_manager.dart';
import '../../cloud_providers/cloud_models.dart';
import 'app_database.dart';

/// Persisted exact-second queue + playback position state stored in Drift.
@immutable
class PersistedPlaybackState {
  /// Creates a [PersistedPlaybackState].
  const PersistedPlaybackState({
    this.cloudAccountId,
    required this.queue,
    required this.currentIndex,
    required this.positionMs,
    this.shuffleEnabled = false,
    this.repeatMode = FluteRepeatMode.off,
  });

  final int? cloudAccountId;
  final List<PlayableTrack> queue;
  final int currentIndex;
  final int positionMs;
  final bool shuffleEnabled;
  final FluteRepeatMode repeatMode;

  /// Active track at [currentIndex], or `null` if invalid.
  PlayableTrack? get currentTrack =>
      (currentIndex >= 0 && currentIndex < queue.length)
      ? queue[currentIndex]
      : null;
}

/// Repository storing exact-second playback state in Drift [PlaybackStates]
/// (metadata JSON only; never stores audio bytes).
class PlaybackStateRepository {
  /// Creates a [PlaybackStateRepository].
  const PlaybackStateRepository(this._db);

  static const int _singletonId = 1;

  final AppDatabase _db;

  /// Saves [state] to row `1` in [PlaybackStates].
  Future<void> saveState(PersistedPlaybackState state) async {
    final String encodedQueue = jsonEncode(
      state.queue.map(_encodeTrack).toList(growable: false),
    );
    await _db
        .into(_db.playbackStates)
        .insertOnConflictUpdate(
          PlaybackStatesCompanion(
            id: const Value<int>(_singletonId),
            cloudAccountId: Value<int?>(state.cloudAccountId),
            queueJson: Value<String>(encodedQueue),
            currentIndex: Value<int>(state.currentIndex),
            positionMs: Value<int>(state.positionMs < 0 ? 0 : state.positionMs),
            shuffleEnabled: Value<bool>(state.shuffleEnabled),
            repeatMode: Value<String>(state.repeatMode.name),
            updatedAt: Value<DateTime>(DateTime.now().toUtc()),
          ),
        );
  }

  /// Loads the latest persisted playback state, or `null` if empty/cleared.
  Future<PersistedPlaybackState?> loadState() async {
    final PlaybackState? row =
        await (_db.select(_db.playbackStates)
              ..where(($PlaybackStatesTable tbl) => tbl.id.equals(_singletonId))
              ..limit(1))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }

    try {
      final Object? rawList = jsonDecode(row.queueJson);
      if (rawList is! List<dynamic> || rawList.isEmpty) {
        return null;
      }
      final List<PlayableTrack> queue = <PlayableTrack>[];
      for (final Object? entry in rawList) {
        if (entry is Map<String, dynamic>) {
          final PlayableTrack? decoded = _decodeTrack(entry);
          if (decoded != null) {
            queue.add(decoded);
          }
        }
      }
      if (queue.isEmpty) {
        return null;
      }
      final int clampedIndex = row.currentIndex.clamp(0, queue.length - 1);
      final FluteRepeatMode repeatMode = FluteRepeatMode.values.firstWhere(
        (FluteRepeatMode mode) => mode.name == row.repeatMode,
        orElse: () => FluteRepeatMode.off,
      );
      return PersistedPlaybackState(
        cloudAccountId: row.cloudAccountId,
        queue: List<PlayableTrack>.unmodifiable(queue),
        currentIndex: clampedIndex,
        positionMs: row.positionMs < 0 ? 0 : row.positionMs,
        shuffleEnabled: row.shuffleEnabled,
        repeatMode: repeatMode,
      );
    } catch (_) {
      return null;
    }
  }

  /// Clears saved playback resume state.
  Future<void> clearState() async {
    await _db.delete(_db.playbackStates).go();
  }

  /// Watches all saved independent queues, ordered by most recently updated.
  Stream<List<SavedQueue>> watchSavedQueues() {
    return (_db.select(_db.savedQueues)
          ..orderBy(<OrderingTerm Function($SavedQueuesTable)>[
            ($SavedQueuesTable tbl) => OrderingTerm.desc(tbl.updatedAt),
            ($SavedQueuesTable tbl) => OrderingTerm.desc(tbl.id),
          ]))
        .watch();
  }

  /// Saves a named independent queue snapshot for 1-tap switching later.
  Future<SavedQueue> saveNamedQueue({
    required String name,
    required PersistedPlaybackState state,
  }) async {
    final String cleanName = name.trim().isEmpty ? 'Saved Queue' : name.trim();
    final String encoded = jsonEncode(
      state.queue.map(_encodeTrack).toList(growable: false),
    );
    return _db
        .into(_db.savedQueues)
        .insertReturning(
          SavedQueuesCompanion(
            name: Value<String>(cleanName),
            queuePayloadJson: Value<String>(encoded),
            currentIndex: Value<int>(
              state.currentIndex < 0 ? 0 : state.currentIndex,
            ),
            positionMs: Value<int>(state.positionMs < 0 ? 0 : state.positionMs),
            shuffleEnabled: Value<bool>(state.shuffleEnabled),
            repeatMode: Value<String>(state.repeatMode.name),
            updatedAt: Value<DateTime>(DateTime.now().toUtc()),
          ),
        );
  }

  /// Decodes a [SavedQueue] row into a runnable [PersistedPlaybackState].
  PersistedPlaybackState? decodeSavedQueue(SavedQueue row) {
    try {
      final Object? rawList = jsonDecode(row.queuePayloadJson);
      if (rawList is! List<dynamic> || rawList.isEmpty) {
        return null;
      }
      final List<PlayableTrack> queue = <PlayableTrack>[];
      for (final Object? entry in rawList) {
        if (entry is Map<String, dynamic>) {
          final PlayableTrack? decoded = _decodeTrack(entry);
          if (decoded != null) {
            queue.add(decoded);
          }
        }
      }
      if (queue.isEmpty) {
        return null;
      }
      final int clampedIndex = row.currentIndex.clamp(0, queue.length - 1);
      final FluteRepeatMode repeatMode = FluteRepeatMode.values.firstWhere(
        (FluteRepeatMode mode) => mode.name == row.repeatMode,
        orElse: () => FluteRepeatMode.off,
      );
      return PersistedPlaybackState(
        queue: List<PlayableTrack>.unmodifiable(queue),
        currentIndex: clampedIndex,
        positionMs: row.positionMs < 0 ? 0 : row.positionMs,
        shuffleEnabled: row.shuffleEnabled,
        repeatMode: repeatMode,
      );
    } catch (_) {
      return null;
    }
  }

  /// Deletes a saved independent queue by [id].
  Future<void> deleteSavedQueue(int id) async {
    await (_db.delete(
      _db.savedQueues,
    )..where(($SavedQueuesTable tbl) => tbl.id.equals(id))).go();
  }

  static Map<String, Object?> _encodeTrack(PlayableTrack track) {
    return <String, Object?>{
      'trackId': track.trackId,
      'cloudType': track.cloudType.storageKey,
      'remoteFileId': track.remoteFileId,
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'durationMs': track.durationMs,
      'mimeType': track.mimeType,
      'sourceType': track.sourceType,
      'sourceProvider': track.sourceProvider,
      'sourceUrl': track.sourceUrl,
      'artworkUrl': track.artworkUrl,
      'excludedFromTaste': track.excludedFromTaste,
      'lyricsOffsetMs': track.lyricsOffsetMs,
    };
  }

  static PlayableTrack? _decodeTrack(Map<String, dynamic> map) {
    final String? remoteFileId = map['remoteFileId'] as String?;
    final String? title = map['title'] as String?;
    final String? cloudKey = map['cloudType'] as String?;
    if (remoteFileId == null || title == null || cloudKey == null) {
      return null;
    }
    try {
      return PlayableTrack(
        trackId: (map['trackId'] as num?)?.toInt() ?? 0,
        cloudType: CloudProviderType.fromStorageKey(cloudKey),
        remoteFileId: remoteFileId,
        title: title,
        artist: map['artist'] as String?,
        album: map['album'] as String?,
        durationMs: (map['durationMs'] as num?)?.toInt(),
        mimeType: map['mimeType'] as String?,
        sourceType: (map['sourceType'] as String?) ?? 'cloud',
        sourceProvider: map['sourceProvider'] as String?,
        sourceUrl: map['sourceUrl'] as String?,
        artworkUrl: map['artworkUrl'] as String?,
        excludedFromTaste: (map['excludedFromTaste'] as bool?) ?? false,
        lyricsOffsetMs: (map['lyricsOffsetMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}
