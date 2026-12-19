import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import 'app_database.dart';
import 'tables.dart';

/// Timeframe options for 100% local Flute Wrapped insights.
enum WrappedTimeRange {
  weekly('Last 7 Days', Duration(days: 7)),
  monthly('Last 30 Days', Duration(days: 30)),
  allTime('All Time', Duration(days: 3650));

  const WrappedTimeRange(this.label, this.window);

  final String label;
  final Duration window;
}

/// Top ranked song entry inside an [FluteWrappedSummary].
@immutable
class WrappedTopSong {
  /// Creates a [WrappedTopSong].
  const WrappedTopSong({
    required this.title,
    this.artist,
    required this.playCount,
    required this.totalListenedMs,
  });

  final String title;
  final String? artist;
  final int playCount;
  final int totalListenedMs;
}

/// Top ranked artist entry inside an [FluteWrappedSummary].
@immutable
class WrappedTopArtist {
  /// Creates a [WrappedTopArtist].
  const WrappedTopArtist({
    required this.artist,
    required this.playCount,
    required this.totalListenedMs,
  });

  final String artist;
  final int playCount;
  final int totalListenedMs;
}

/// Aggregated local listening insights computed purely on-device from Drift
/// [ListeningEvents] (zero remote tracking).
@immutable
class FluteWrappedSummary {
  /// Creates an [FluteWrappedSummary].
  const FluteWrappedSummary({
    required this.range,
    required this.totalListenedDuration,
    required this.totalPlays,
    required this.topSongs,
    required this.topArtists,
  });

  final WrappedTimeRange range;
  final Duration totalListenedDuration;
  final int totalPlays;
  final List<WrappedTopSong> topSongs;
  final List<WrappedTopArtist> topArtists;
}

/// Persists and summarizes 100% local listening telemetry in Drift
/// [ListeningEvents] while honoring Private Session and `excludedFromTaste`.
class ListeningStatsService {
  /// Creates a [ListeningStatsService].
  ListeningStatsService(this._db, {DateTime Function()? nowProvider})
    : _nowProvider = nowProvider ?? DateTime.now;

  final AppDatabase _db;
  final DateTime Function() _nowProvider;

  /// Records a completed or meaningful listening slice into Drift unless
  /// [isPrivateSession] or [excludedFromTaste] is active.
  Future<void> recordListeningEvent({
    int? trackId,
    required String title,
    String? artist,
    required Duration listened,
    bool isPrivateSession = false,
    bool excludedFromTaste = false,
  }) async {
    if (isPrivateSession || excludedFromTaste) {
      return;
    }
    final int listenedMs = listened.inMilliseconds;
    if (listenedMs < 5000 || title.trim().isEmpty) {
      return;
    }
    await _db
        .into(_db.listeningEvents)
        .insert(
          ListeningEventsCompanion(
            trackId: Value<int?>(
              trackId != null && trackId > 0 ? trackId : null,
            ),
            title: Value<String>(title.trim()),
            artist: Value<String?>(
              artist?.trim().isNotEmpty == true ? artist!.trim() : null,
            ),
            listenedMs: Value<int>(listenedMs),
            playedAt: Value<DateTime>(_nowProvider().toUtc()),
          ),
        );
  }

  /// Builds an [FluteWrappedSummary] for [range], cross-referencing any live
  /// [Tracks] marked `excludedFromTaste` so skipped taste tracks never appear.
  Future<FluteWrappedSummary> buildSummary(WrappedTimeRange range) async {
    final DateTime now = _nowProvider().toUtc();
    final DateTime cutoff = now.subtract(range.window);

    final List<ListeningEvent> events =
        await (_db.select(_db.listeningEvents)..where(
              ($ListeningEventsTable tbl) =>
                  tbl.playedAt.isBiggerOrEqualValue(cutoff),
            ))
            .get();

    final List<Track> excludedRows = await (_db.select(
      _db.tracks,
    )..where(($TracksTable tbl) => tbl.excludedFromTaste.equals(true))).get();
    final Set<int> excludedTrackIds = excludedRows
        .map((Track t) => t.id)
        .toSet();

    int totalMs = 0;
    int totalPlays = 0;
    final Map<String, ({String title, String? artist, int plays, int ms})>
    songBuckets =
        <String, ({String title, String? artist, int plays, int ms})>{};
    final Map<String, ({String artist, int plays, int ms})> artistBuckets =
        <String, ({String artist, int plays, int ms})>{};

    for (final ListeningEvent event in events) {
      if (event.trackId != null && excludedTrackIds.contains(event.trackId)) {
        continue;
      }
      totalMs += event.listenedMs;
      totalPlays += 1;

      final String cleanTitle = event.title.trim();
      final String? cleanArtist = event.artist?.trim();
      final String songKey =
          '${cleanTitle.toLowerCase()}|${(cleanArtist ?? '').toLowerCase()}';
      final existingSong = songBuckets[songKey];
      songBuckets[songKey] = (
        title: existingSong?.title ?? cleanTitle,
        artist: existingSong?.artist ?? cleanArtist,
        plays: (existingSong?.plays ?? 0) + 1,
        ms: (existingSong?.ms ?? 0) + event.listenedMs,
      );

      if (cleanArtist != null && cleanArtist.isNotEmpty) {
        final String primaryArtist = cleanArtist.split(',').first.trim();
        if (primaryArtist.isNotEmpty) {
          final String artistKey = primaryArtist.toLowerCase();
          final existingArtist = artistBuckets[artistKey];
          artistBuckets[artistKey] = (
            artist: existingArtist?.artist ?? primaryArtist,
            plays: (existingArtist?.plays ?? 0) + 1,
            ms: (existingArtist?.ms ?? 0) + event.listenedMs,
          );
        }
      }
    }

    final List<WrappedTopSong> topSongs =
        songBuckets.values
            .map(
              (e) => WrappedTopSong(
                title: e.title,
                artist: e.artist,
                playCount: e.plays,
                totalListenedMs: e.ms,
              ),
            )
            .toList(growable: false)
          ..sort((WrappedTopSong a, WrappedTopSong b) {
            final int byMs = b.totalListenedMs.compareTo(a.totalListenedMs);
            return byMs != 0 ? byMs : b.playCount.compareTo(a.playCount);
          });

    final List<WrappedTopArtist> topArtists =
        artistBuckets.values
            .map(
              (e) => WrappedTopArtist(
                artist: e.artist,
                playCount: e.plays,
                totalListenedMs: e.ms,
              ),
            )
            .toList(growable: false)
          ..sort((WrappedTopArtist a, WrappedTopArtist b) {
            final int byMs = b.totalListenedMs.compareTo(a.totalListenedMs);
            return byMs != 0 ? byMs : b.playCount.compareTo(a.playCount);
          });

    return FluteWrappedSummary(
      range: range,
      totalListenedDuration: Duration(milliseconds: totalMs),
      totalPlays: totalPlays,
      topSongs: List<WrappedTopSong>.unmodifiable(topSongs.take(5)),
      topArtists: List<WrappedTopArtist>.unmodifiable(topArtists.take(5)),
    );
  }
}
