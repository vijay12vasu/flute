import 'package:drift/drift.dart';

import 'dart:io';

import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

import '../../cloud_providers/cloud_models.dart';
import '../config/app_config.dart';
import 'tables.dart';

part 'app_database.g.dart';

/// Local SQLite metadata database for Flute backed by Drift.
///
/// Stores strictly lightweight text/numeric metadata (connected cloud accounts,
/// track descriptors, playlists, and playlist ordering). Audio bytes are never
/// cached or stored locally.
@DriftDatabase(
  tables: <Type>[
    CloudAccounts,
    Tracks,
    Playlists,
    PlaylistTracks,
    PlaybackStates,
    RecentSearches,
    PlaylistHiddenTracks,
    ListeningEvents,
    SavedQueues,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Opens the persistent metadata database or uses an injected [executor]
  /// (for example `NativeDatabase.memory()` in tests).
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      if (from < 2) {
        await m.addColumn(tracks, tracks.isFavorite);
        await m.addColumn(tracks, tracks.playCount);
        await m.addColumn(tracks, tracks.lastPlayedAt);
        await m.addColumn(tracks, tracks.hasCustomTitle);
      }
      if (from < 3) {
        await m.addColumn(tracks, tracks.sourceType);
        await m.addColumn(tracks, tracks.sourceUrl);
      }
      if (from < 4) {
        await m.addColumn(tracks, tracks.artworkUrl);
      }
      if (from < 5) {
        await m.addColumn(tracks, tracks.sourceProvider);
      }
      if (from < 6) {
        await m.addColumn(tracks, tracks.inLibrary);
      }
      if (from < 7) {
        await m.createTable(playbackStates);
        // Enforce strict Library separation for any legacy online-search
        // tracks persisted prior to schema v7.
        await customStatement(
          "UPDATE tracks SET in_library = 0 WHERE source_type = 'online' AND (source_provider IS NULL OR source_provider != 'direct_url')",
        );
      }
      if (from < 8) {
        await m.addColumn(playlists, playlists.isPinned);
        await m.addColumn(playlists, playlists.pinnedAt);
        await m.createTable(recentSearches);
      }
      if (from < 9) {
        await m.addColumn(tracks, tracks.snoozedUntil);
        await m.addColumn(tracks, tracks.excludedFromTaste);
        await m.addColumn(tracks, tracks.lyricsOffsetMs);
        await m.addColumn(playlists, playlists.customCoverPath);
        await m.addColumn(playlists, playlists.sortMode);
        await m.createTable(playlistHiddenTracks);
        await m.createTable(listeningEvents);
        await m.createTable(savedQueues);
      }
      if (from < 10) {
        await m.addColumn(tracks, tracks.translatedLyricsCacheJson);
        await m.addColumn(playlists, playlists.lastPlayedTrackId);
        await m.addColumn(playlists, playlists.lastPlayedPositionMs);
        await m.addColumn(playlists, playlists.sortMostPlayed);
      }
    },
    beforeOpen: (OpeningDetails details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_tracks_account_library ON tracks (cloud_account_id, in_library)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_tracks_play_count ON tracks (play_count DESC)',
      );
      await customStatement(
        'CREATE INDEX IF NOT EXISTS idx_playlist_tracks_order ON playlist_tracks (playlist_id, sort_order)',
      );
    },
  );

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final Directory supportDirectory = await getApplicationSupportDirectory();
      final File databaseFile = File(
        '${supportDirectory.path}/${AppConfig.databaseName}',
      );
      return NativeDatabase.createInBackground(
        databaseFile,
        setup: (database) {
          database.execute('PRAGMA journal_mode = WAL');
          database.execute('PRAGMA synchronous = NORMAL');
        },
      );
    });
  }
}
