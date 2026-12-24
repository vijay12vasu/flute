import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/providers/connectivity_providers.dart';
import '../../../online_music/online_music_models.dart';
import '../../../online_music/online_music_provider.dart';
import '../../../online_music/strict_query_relevance_filter.dart';
import '../../playlists/presentation/playlist_providers.dart';

/// Cached activity-seeded suggestions payload for [HomeScreen].
class HomeSuggestionsResult {
  const HomeSuggestionsResult({
    required this.subtitle,
    required this.tracks,
    required this.seedFingerprint,
  });

  final String subtitle;
  final List<OnlineTrackResult> tracks;
  final String seedFingerprint;

  static const HomeSuggestionsResult empty = HomeSuggestionsResult(
    subtitle: 'Fresh picks for you',
    tracks: <OnlineTrackResult>[],
    seedFingerprint: 'empty',
  );
}

class _CachedSuggestionsEntry {
  const _CachedSuggestionsEntry({
    required this.result,
    required this.expiresAt,
  });

  final HomeSuggestionsResult result;
  final DateTime expiresAt;
}

class _HomeSuggestionsCache {
  static const Duration _ttl = Duration(minutes: 20);
  final Map<String, _CachedSuggestionsEntry> _entries =
      <String, _CachedSuggestionsEntry>{};

  HomeSuggestionsResult? get(String key) {
    final _CachedSuggestionsEntry? entry = _entries[key];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) {
      _entries.remove(key);
      return null;
    }
    return entry.result;
  }

  void put(String key, HomeSuggestionsResult result) {
    _entries[key] = _CachedSuggestionsEntry(
      result: result,
      expiresAt: DateTime.now().add(_ttl),
    );
  }

  void invalidateAccount(int accountId) {
    final String prefix = '$accountId|';
    _entries.removeWhere((String k, _) => k.startsWith(prefix));
  }
}

final _HomeSuggestionsCache _suggestionsCache = _HomeSuggestionsCache();

/// Manual refresh trigger counter for [HomeScreen]'s Suggested for you shelf.
class HomeSuggestionsRefreshNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void refresh(int accountId) {
    _suggestionsCache.invalidateAccount(accountId);
    state++;
  }
}

final NotifierProvider<HomeSuggestionsRefreshNotifier, int>
homeSuggestionsRefreshProvider =
    NotifierProvider<HomeSuggestionsRefreshNotifier, int>(
      HomeSuggestionsRefreshNotifier.new,
    );

/// Derives weighted top artists & seed song context from local Drift activity,
/// excludes every already-saved or recently played track, and caches new-song
/// suggestions for 20 minutes per account + seed fingerprint.
final homeSuggestionsProvider =
    FutureProvider.family<HomeSuggestionsResult, int>((
      Ref ref,
      int accountId,
    ) async {
      final int refreshTick = ref.watch(homeSuggestionsRefreshProvider);
      final AsyncValue<List<Track>> allTracksAsync = ref.watch(
        allAccountTracksProvider(accountId),
      );
      if (allTracksAsync.isLoading && !allTracksAsync.hasValue) {
        return HomeSuggestionsResult.empty;
      }
      final List<Track> allTracks = allTracksAsync.value ?? const <Track>[];
      final List<Track> recentTracks =
          ref.watch(recentlyPlayedTracksProvider(accountId)).value ??
          const <Track>[];

      final _SeedActivity seed = _buildSeedActivity(
        allTracks: allTracks,
        recentTracks: recentTracks,
      );
      final String cacheKey = '$accountId|${seed.fingerprint}|r$refreshTick';
      final HomeSuggestionsResult? cached = _suggestionsCache.get(cacheKey);
      if (cached != null) {
        return cached;
      }

      final bool isOnline = await ref
          .read(connectivityServiceProvider)
          .checkOnline()
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      if (!isOnline) {
        return HomeSuggestionsResult.empty;
      }

      final OnlineMusicProvider provider = ref.read(onlineMusicProvider);
      final List<OnlineTrackResult> candidates = <OnlineTrackResult>[];

      try {
        if (seed.topArtists.isEmpty) {
          if (provider is DiscoverableOnlineMusicProvider) {
            final List<OnlineTrackResult> trending = await provider
                .fetchTrendingTracks(limit: 16)
                .timeout(const Duration(seconds: 4));
            candidates.addAll(trending);
          } else {
            return HomeSuggestionsResult.empty;
          }
        } else {
          final List<Future<List<OnlineTrackResult>>> lookups =
              <Future<List<OnlineTrackResult>>>[];

          if (provider is RadioCapableOnlineMusicProvider &&
              seed.anchorTrack != null) {
            final Track anchor = seed.anchorTrack!;
            lookups.add(
              provider
                  .buildTasteRadioQueue(
                    OnlineTrackResult(
                      providerId:
                          anchor.sourceProvider ??
                          OnlineSourceProviders.jiosaavn,
                      remoteId: anchor.remoteFileId,
                      title: anchor.title,
                      artist: anchor.artist,
                      album: anchor.album,
                      durationMs: anchor.durationMs,
                      artworkUrl: anchor.artworkUrl,
                      encryptedMediaUrl:
                          anchor.sourceUrl ?? anchor.remoteFileId,
                    ),
                    tasteArtists: seed.topArtists,
                    limit: 14,
                  )
                  .timeout(const Duration(seconds: 4))
                  .catchError((Object _) => const <OnlineTrackResult>[]),
            );
          }

          final int artistQueries = seed.topArtists.length.clamp(1, 2);
          for (int i = 0; i < artistQueries; i++) {
            final int offsetIndex = (i + refreshTick) % seed.topArtists.length;
            final String artist = seed.topArtists[offsetIndex];
            lookups.add(
              provider
                  .searchSongs('$artist best songs', limit: 12)
                  .timeout(const Duration(seconds: 4))
                  .then((OnlineSearchPage p) => p.items)
                  .catchError((Object _) => const <OnlineTrackResult>[]),
            );
          }

          final List<List<OnlineTrackResult>> batches = await Future.wait(
            lookups,
          );
          for (final List<OnlineTrackResult> batch in batches) {
            candidates.addAll(batch);
          }
        }
      } catch (_) {
        return HomeSuggestionsResult.empty;
      }

      final List<OnlineTrackResult> filtered = <OnlineTrackResult>[];
      final Set<String> seenKeys = <String>{...seed.excludedTitleArtistKeys};
      final Set<String> seenRemoteIds = <String>{...seed.excludedRemoteIds};

      for (final OnlineTrackResult item in candidates) {
        if (StrictQueryRelevanceFilter.containsDerivativeKeyword(
          '${item.title} ${item.artist ?? ''}',
        )) {
          continue;
        }
        final String remoteKey = LibraryRepository.onlineRemoteFileId(item);
        if (seed.excludedRemoteIds.contains(item.remoteId) ||
            seed.excludedRemoteIds.contains(remoteKey) ||
            !seenRemoteIds.add(remoteKey)) {
          continue;
        }
        final String titleArtistKey = _normalizedTrackKey(
          item.title,
          item.artist,
        );
        if (titleArtistKey.isEmpty || !seenKeys.add(titleArtistKey)) {
          continue;
        }
        filtered.add(item);
        if (filtered.length >= 6) {
          break;
        }
      }

      if (filtered.isEmpty) {
        return HomeSuggestionsResult.empty;
      }

      final String subtitle = seed.topArtists.isEmpty
          ? 'Discover new songs'
          : 'Based on ${seed.topArtists.first}';

      final HomeSuggestionsResult resolved = HomeSuggestionsResult(
        subtitle: subtitle,
        tracks: List<OnlineTrackResult>.unmodifiable(filtered),
        seedFingerprint: seed.fingerprint,
      );
      _suggestionsCache.put(cacheKey, resolved);
      return resolved;
    });

String _normalizedTrackKey(String title, String? artist) {
  final String cleanTitle = StrictQueryRelevanceFilter.cleanStudioTitle(title)
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleanTitle.isEmpty) return '';
  final String cleanArtist = (artist ?? '')
      .toLowerCase()
      .replaceAll(RegExp(r'\s*-\s*topic$'), '')
      .split(RegExp(r'[,&]'))
      .first
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return '$cleanTitle|$cleanArtist';
}

class _SeedActivity {
  const _SeedActivity({
    required this.topArtists,
    required this.anchorTrack,
    required this.excludedTitleArtistKeys,
    required this.excludedRemoteIds,
    required this.fingerprint,
  });

  final List<String> topArtists;
  final Track? anchorTrack;
  final Set<String> excludedTitleArtistKeys;
  final Set<String> excludedRemoteIds;
  final String fingerprint;
}

_SeedActivity _buildSeedActivity({
  required List<Track> allTracks,
  required List<Track> recentTracks,
}) {
  final Map<int, Track> combinedById = <int, Track>{
    for (final Track t in allTracks) t.id: t,
    for (final Track t in recentTracks) t.id: t,
  };
  final Set<String> excludedKeys = <String>{};
  final Set<String> excludedRemoteIds = <String>{};
  final Map<String, double> artistScores = <String, double>{};
  final DateTime now = DateTime.now();

  Track? topAnchor;
  double bestTrackScore = -1;

  for (final Track track in combinedById.values) {
    final String key = _normalizedTrackKey(track.title, track.artist);
    if (key.isNotEmpty) {
      excludedKeys.add(key);
    }
    excludedRemoteIds.add(track.remoteFileId);

    if (track.excludedFromTaste || LibraryRepository.isTrackSnoozed(track)) {
      continue;
    }

    final int recencyHours = track.lastPlayedAt == null
        ? 9999
        : now.difference(track.lastPlayedAt!).inHours.clamp(0, 9999);
    final double recencyBonus = recencyHours <= 24
        ? 6.0
        : (recencyHours <= 168 ? 3.0 : 0.5);
    final double trackScore =
        (track.playCount * 3.0) + (track.isFavorite ? 5.0 : 0.0) + recencyBonus;

    if (trackScore > bestTrackScore && track.title.trim().isNotEmpty) {
      bestTrackScore = trackScore;
      topAnchor = track;
    }

    final String artist = (track.artist ?? '')
        .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
        .split(RegExp(r'[,&]'))
        .first
        .trim();
    if (artist.isNotEmpty && artist.toLowerCase() != 'unknown artist') {
      artistScores.update(
        artist,
        (double prev) => prev + trackScore,
        ifAbsent: () => trackScore,
      );
    }
  }

  final List<String> topArtists = artistScores.keys.toList()
    ..sort(
      (String a, String b) => artistScores[b]!.compareTo(artistScores[a]!),
    );
  final List<String> limitedArtists = topArtists
      .take(3)
      .toList(growable: false);
  final String fingerprint =
      '${limitedArtists.join(',')}|${topAnchor?.id ?? 0}|${excludedKeys.length}';

  return _SeedActivity(
    topArtists: limitedArtists,
    anchorTrack: topAnchor,
    excludedTitleArtistKeys: excludedKeys,
    excludedRemoteIds: excludedRemoteIds,
    fingerprint: fingerprint,
  );
}
