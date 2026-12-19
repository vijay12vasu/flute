import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../online_music/online_music_models.dart';
import 'app_database.dart';

/// Decoded persisted recent search item (either a query string or a clicked
/// [OnlineTrackResult]).
@immutable
class RecentSearchItem {
  /// Creates a [RecentSearchItem].
  const RecentSearchItem({
    required this.entryKey,
    required this.isTrack,
    required this.title,
    this.subtitle,
    this.artworkUrl,
    this.track,
    required this.updatedAt,
  });

  final String entryKey;
  final bool isTrack;
  final String title;
  final String? subtitle;
  final String? artworkUrl;
  final OnlineTrackResult? track;
  final DateTime updatedAt;
}

/// Repository persisting recent search queries and clicked songs/artists in
/// Drift (`RecentSearches`) capped cleanly at [maxEntries] items.
class RecentSearchRepository {
  /// Creates a [RecentSearchRepository].
  const RecentSearchRepository(this._db);

  static const int maxEntries = 15;

  final AppDatabase _db;

  /// Watches played-only recent search items (tracks and opened artists/albums),
  /// ordered newest-first. Raw typed search strings are never returned.
  Stream<List<RecentSearchItem>> watchRecentEntries({int limit = maxEntries}) {
    final int bounded = limit.clamp(1, maxEntries);
    return (_db.select(_db.recentSearches)
          ..where(
            ($RecentSearchesTable tbl) =>
                tbl.entryType.equals('track') | tbl.entryType.equals('entity'),
          )
          ..orderBy(<OrderingTerm Function($RecentSearchesTable)>[
            ($RecentSearchesTable tbl) => OrderingTerm.desc(tbl.updatedAt),
            ($RecentSearchesTable tbl) => OrderingTerm.desc(tbl.id),
          ])
          ..limit(bounded))
        .watch()
        .map(
          (List<RecentSearchRecord> rows) =>
              rows.map(_decodeRecord).toList(growable: false),
        );
  }

  /// Fetches played-only recent search items synchronously from SQLite.
  Future<List<RecentSearchItem>> getRecentEntries({
    int limit = maxEntries,
  }) async {
    final int bounded = limit.clamp(1, maxEntries);
    final List<RecentSearchRecord> rows =
        await (_db.select(_db.recentSearches)
              ..where(
                ($RecentSearchesTable tbl) =>
                    tbl.entryType.equals('track') |
                    tbl.entryType.equals('entity'),
              )
              ..orderBy(<OrderingTerm Function($RecentSearchesTable)>[
                ($RecentSearchesTable tbl) => OrderingTerm.desc(tbl.updatedAt),
                ($RecentSearchesTable tbl) => OrderingTerm.desc(tbl.id),
              ])
              ..limit(bounded))
            .get();
    return rows.map(_decodeRecord).toList(growable: false);
  }

  /// Records a tapped artist or album entity from Search so users can jump back
  /// in cleanly without polluting history with raw typed strings.
  Future<void> recordEntity({
    required String entityKey,
    required String title,
    String? subtitle,
    String? artworkUrl,
  }) async {
    final String clean = title.trim();
    if (clean.isEmpty) {
      return;
    }
    await _upsert(
      entryKey: 'e:$entityKey',
      entryType: 'entity',
      title: clean,
      subtitle: subtitle,
      artworkUrl: artworkUrl,
    );
  }

  /// Records or bumps a tapped [OnlineTrackResult] with cover art and artist.
  Future<void> recordTrack(OnlineTrackResult track) async {
    final String key = 't:${track.providerId}:${track.remoteId}';
    final String payload = jsonEncode(<String, Object?>{
      'providerId': track.providerId,
      'remoteId': track.remoteId,
      'title': track.title,
      'encryptedMediaUrl': track.encryptedMediaUrl,
      'durationMs': track.durationMs,
      'supports320kbps': track.supports320kbps,
      'artist': track.artist,
      'album': track.album,
      'artworkUrl': track.artworkUrl,
      'artistId': track.artistId,
      'albumId': track.albumId,
    });
    await _upsert(
      entryKey: key,
      entryType: 'track',
      title: track.title,
      subtitle: track.artist,
      artworkUrl: track.artworkUrl,
      trackPayloadJson: payload,
    );
  }

  /// Removes a single recent search entry by [entryKey].
  Future<void> removeEntry(String entryKey) async {
    await (_db.delete(
      _db.recentSearches,
    )..where(($RecentSearchesTable tbl) => tbl.entryKey.equals(entryKey))).go();
  }

  /// Clears all persisted recent searches.
  Future<void> clearAll() async {
    await _db.delete(_db.recentSearches).go();
  }

  Future<void> _upsert({
    required String entryKey,
    required String entryType,
    required String title,
    String? subtitle,
    String? artworkUrl,
    String? trackPayloadJson,
  }) async {
    final DateTime now = DateTime.now();
    await _db.transaction(() async {
      final RecentSearchRecord? existing =
          await (_db.select(_db.recentSearches)
                ..where(
                  ($RecentSearchesTable tbl) => tbl.entryKey.equals(entryKey),
                )
                ..limit(1))
              .getSingleOrNull();
      if (existing != null) {
        await (_db.update(_db.recentSearches)
              ..where(($RecentSearchesTable tbl) => tbl.id.equals(existing.id)))
            .write(
              RecentSearchesCompanion(
                entryType: Value<String>(entryType),
                title: Value<String>(title),
                subtitle: Value<String?>(subtitle),
                artworkUrl: Value<String?>(artworkUrl),
                trackPayloadJson: Value<String?>(trackPayloadJson),
                updatedAt: Value<DateTime>(now),
              ),
            );
      } else {
        await _db
            .into(_db.recentSearches)
            .insert(
              RecentSearchesCompanion(
                entryKey: Value<String>(entryKey),
                entryType: Value<String>(entryType),
                title: Value<String>(title),
                subtitle: Value<String?>(subtitle),
                artworkUrl: Value<String?>(artworkUrl),
                trackPayloadJson: Value<String?>(trackPayloadJson),
                updatedAt: Value<DateTime>(now),
              ),
            );
      }

      final List<RecentSearchRecord> all =
          await (_db.select(_db.recentSearches)
                ..orderBy(<OrderingTerm Function($RecentSearchesTable)>[
                  ($RecentSearchesTable tbl) =>
                      OrderingTerm.desc(tbl.updatedAt),
                  ($RecentSearchesTable tbl) => OrderingTerm.desc(tbl.id),
                ]))
              .get();
      if (all.length > maxEntries) {
        final List<int> staleIds = all
            .skip(maxEntries)
            .map((e) => e.id)
            .toList(growable: false);
        await (_db.delete(
          _db.recentSearches,
        )..where(($RecentSearchesTable tbl) => tbl.id.isIn(staleIds))).go();
      }
    });
  }

  RecentSearchItem _decodeRecord(RecentSearchRecord record) {
    OnlineTrackResult? decodedTrack;
    final String? raw = record.trackPayloadJson;
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final Object? parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) {
          decodedTrack = OnlineTrackResult(
            providerId:
                (parsed['providerId'] as String?) ??
                OnlineSourceProviders.jiosaavn,
            remoteId: (parsed['remoteId'] as String?) ?? '',
            title: (parsed['title'] as String?) ?? record.title,
            encryptedMediaUrl: (parsed['encryptedMediaUrl'] as String?) ?? '',
            durationMs: (parsed['durationMs'] as num?)?.toInt(),
            supports320kbps: (parsed['supports320kbps'] as bool?) ?? false,
            artist: parsed['artist'] as String?,
            album: parsed['album'] as String?,
            artworkUrl: parsed['artworkUrl'] as String?,
            artistId: parsed['artistId'] as String?,
            albumId: parsed['albumId'] as String?,
          );
        }
      } catch (_) {
        decodedTrack = null;
      }
    }
    return RecentSearchItem(
      entryKey: record.entryKey,
      isTrack: record.entryType == 'track' && decodedTrack != null,
      title: record.title,
      subtitle: record.subtitle,
      artworkUrl: record.artworkUrl,
      track: decodedTrack,
      updatedAt: record.updatedAt,
    );
  }
}
