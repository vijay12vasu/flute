import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/recent_search_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../online_music/online_music.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../onboarding/presentation/auth_session_provider.dart';
import 'search_personalization.dart';

/// Watches played-only recent items (tracks and opened artists/albums) for
/// the Spotify-style Search Recent section.
final StreamProvider<List<RecentSearchItem>> recentSearchItemsProvider =
    StreamProvider<List<RecentSearchItem>>(
      (Ref ref) =>
          ref.watch(recentSearchRepositoryProvider).watchRecentEntries(),
    );

/// Injectable clock used to test Trending staleness thresholds deterministically.
@visibleForTesting
final Provider<DateTime Function()> trendingClockProvider =
    Provider<DateTime Function()>((_) => DateTime.now);

/// Self-updating Trending Now controller with 15-minute staleness tracking and
/// stale-while-revalidate background refreshes.
class TrendingTracksController extends AsyncNotifier<List<OnlineTrackResult>> {
  /// Creates a [TrendingTracksController], optionally seeded for tests.
  TrendingTracksController({this.seedTracks});

  static const Duration staleThreshold = Duration(minutes: 15);

  final List<OnlineTrackResult>? seedTracks;
  DateTime? _lastFetchedAt;
  Future<void>? _inFlightRefresh;
  bool _needsRecoveryRetry = false;
  bool _disposed = false;

  DateTime Function() get _now => ref.read(trendingClockProvider);

  /// Timestamp of the last non-empty Trending Now fetch.
  DateTime? get lastFetchedAt => _lastFetchedAt;

  /// Whether cached Trending Now data is absent or at least 15 minutes old.
  bool get isStale {
    final DateTime? fetchedAt = _lastFetchedAt;
    if (fetchedAt == null) return true;
    return _now().difference(fetchedAt) >= staleThreshold;
  }

  @override
  Future<List<OnlineTrackResult>> build() async {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    if (seedTracks != null) {
      _lastFetchedAt = _now();
      _needsRecoveryRetry = false;
      return seedTracks!;
    }
    final OnlineMusicProvider provider = ref.watch(onlineMusicProvider);
    try {
      final List<OnlineTrackResult> items = await provider.fetchTrendingTracks(
        limit: 16,
      );
      if (items.isNotEmpty) {
        _lastFetchedAt = _now();
        _needsRecoveryRetry = false;
      } else {
        _lastFetchedAt = null;
        _needsRecoveryRetry = true;
      }
      return items;
    } catch (_) {
      _lastFetchedAt = null;
      _needsRecoveryRetry = true;
      return const <OnlineTrackResult>[];
    }
  }

  /// Refreshes Trending Now in the background when stale (or when [force] is
  /// true), keeping currently displayed tracks visible and preserving them if
  /// the background request fails or returns empty.
  Future<void> refreshIfStale({bool force = false}) async {
    if (seedTracks != null || _disposed) {
      return;
    }
    if (_inFlightRefresh != null) {
      return _inFlightRefresh!;
    }
    final List<OnlineTrackResult> current =
        state.value ?? const <OnlineTrackResult>[];
    if (!force && !isStale && (current.isNotEmpty || !_needsRecoveryRetry)) {
      return;
    }
    final Future<void> task = _runStaleRefresh(current);
    _inFlightRefresh = task;
    try {
      await task;
    } finally {
      if (identical(_inFlightRefresh, task)) {
        _inFlightRefresh = null;
      }
    }
  }

  Future<void> _runStaleRefresh(List<OnlineTrackResult> current) async {
    try {
      final List<OnlineTrackResult> fresh = await ref
          .read(onlineMusicProvider)
          .fetchTrendingTracks(limit: 16, forceRefresh: true);
      if (_disposed) return;
      if (fresh.isNotEmpty) {
        _lastFetchedAt = _now();
        _needsRecoveryRetry = false;
        state = AsyncData<List<OnlineTrackResult>>(fresh);
      } else {
        _needsRecoveryRetry = current.isEmpty;
      }
    } catch (_) {
      if (_disposed) return;
      _needsRecoveryRetry = current.isEmpty;
    }
  }
}

/// Self-updating Trending Now tracks surfaced on the empty Search screen.
final AsyncNotifierProvider<TrendingTracksController, List<OnlineTrackResult>>
trendingTracksProvider =
    AsyncNotifierProvider<TrendingTracksController, List<OnlineTrackResult>>(
      TrendingTracksController.new,
    );

/// Immutable paginated & progressive-streaming UI state for Online Search.
@immutable
class OnlineSearchState {
  /// Creates an [OnlineSearchState].
  const OnlineSearchState({
    this.query = '',
    this.sourceFilter = OnlineSearchSourceFilter.all,
    this.categoryFilter = OnlineSearchCategory.all,
    this.isLoading = false,
    this.isPartialRefreshing = false,
    this.isLoadingMore = false,
    this.results = const <OnlineTrackResult>[],
    this.artists = const <OnlineArtistHighlight>[],
    this.albums = const <OnlineAlbumHighlight>[],
    this.suggestions = const <String>[],
    this.correctedQuery,
    this.recentQueries = const <String>[],
    this.showSuggestions = false,
    this.page = 1,
    this.hasMore = false,
    this.total = 0,
    this.errorMessage,
    this.loadMoreError,
    this.isNetworkError = false,
    this.serversUnreachable = false,
  });

  final String query;
  final OnlineSearchSourceFilter sourceFilter;
  final OnlineSearchCategory categoryFilter;
  final bool isLoading;
  final bool isPartialRefreshing;
  final bool isLoadingMore;
  final List<OnlineTrackResult> results;
  final List<OnlineArtistHighlight> artists;
  final List<OnlineAlbumHighlight> albums;
  final List<String> suggestions;
  final String? correctedQuery;
  final List<String> recentQueries;
  final bool showSuggestions;
  final int page;
  final bool hasMore;
  final int total;
  final String? errorMessage;
  final String? loadMoreError;
  final bool isNetworkError;
  final bool serversUnreachable;

  OnlineSearchState copyWith({
    String? query,
    OnlineSearchSourceFilter? sourceFilter,
    OnlineSearchCategory? categoryFilter,
    bool? isLoading,
    bool? isPartialRefreshing,
    bool? isLoadingMore,
    List<OnlineTrackResult>? results,
    List<OnlineArtistHighlight>? artists,
    List<OnlineAlbumHighlight>? albums,
    List<String>? suggestions,
    String? correctedQuery,
    bool clearCorrectedQuery = false,
    List<String>? recentQueries,
    bool? showSuggestions,
    int? page,
    bool? hasMore,
    int? total,
    String? errorMessage,
    bool clearError = false,
    String? loadMoreError,
    bool clearLoadMoreError = false,
    bool? isNetworkError,
    bool? serversUnreachable,
  }) {
    return OnlineSearchState(
      query: query ?? this.query,
      sourceFilter: sourceFilter ?? this.sourceFilter,
      categoryFilter: categoryFilter ?? this.categoryFilter,
      isLoading: isLoading ?? this.isLoading,
      isPartialRefreshing: isPartialRefreshing ?? this.isPartialRefreshing,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      results: results ?? this.results,
      artists: artists ?? this.artists,
      albums: albums ?? this.albums,
      suggestions: suggestions ?? this.suggestions,
      correctedQuery: clearCorrectedQuery
          ? null
          : (correctedQuery ?? this.correctedQuery),
      recentQueries: recentQueries ?? this.recentQueries,
      showSuggestions: showSuggestions ?? this.showSuggestions,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      total: total ?? this.total,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      loadMoreError: clearLoadMoreError
          ? null
          : (loadMoreError ?? this.loadMoreError),
      isNetworkError: isNetworkError ?? this.isNetworkError,
      serversUnreachable: serversUnreachable ?? this.serversUnreachable,
    );
  }
}

/// Manages fast (`100ms` suggestions + `150ms` debounce at `>= 2` chars)
/// progressive first-byte live-typing online search, 0ms instant local hits,
/// RAM pre-warming for top hits, pagination, and zero raw `TimeoutException` UI
/// leakage.
class OnlineSearchController extends Notifier<OnlineSearchState> {
  static const Duration _suggestDebounceDelay = Duration(milliseconds: 100);
  static const Duration _searchDebounceDelay = Duration(milliseconds: 150);
  static const int defaultPageLimit = 30;

  Timer? _suggestDebounce;
  Timer? _searchDebounce;
  StreamSubscription<OnlineSearchPage>? _progressiveSubscription;
  int _searchGeneration = 0;
  int? _lastAccountId;

  @override
  OnlineSearchState build() {
    ref.onDispose(() {
      _suggestDebounce?.cancel();
      _suggestDebounce = null;
      _searchDebounce?.cancel();
      _searchDebounce = null;
      _progressiveSubscription?.cancel();
      _progressiveSubscription = null;
    });
    return const OnlineSearchState();
  }

  /// Switches the visible category filter chip (`All`, `Songs`, `Artists`, `Albums`).
  void setCategoryFilter(OnlineSearchCategory category) {
    if (state.categoryFilter != category) {
      state = state.copyWith(categoryFilter: category);
    }
  }

  ({SearchPersonalProfile profile, String? learnedKey, int? accountId})
  _readPersonalization(String query, {int? accountId}) {
    int? resolvedAccountId = accountId ?? _lastAccountId;
    if (resolvedAccountId == null) {
      try {
        resolvedAccountId = ref.read(authSessionProvider).value?.id;
      } catch (_) {
        resolvedAccountId = null;
      }
    }
    if (resolvedAccountId != null) {
      _lastAccountId = resolvedAccountId;
    }
    SearchPersonalProfile profile = SearchPersonalProfile.empty;
    if (resolvedAccountId != null) {
      try {
        profile = ref.read(searchPersonalProfileProvider(resolvedAccountId));
      } catch (_) {}
    }
    String? learnedKey;
    try {
      learnedKey = ref
          .read(searchClickLearningProvider.notifier)
          .bestLearnedKeyForQuery(query);
    } catch (_) {}
    return (
      profile: profile,
      learnedKey: learnedKey,
      accountId: resolvedAccountId,
    );
  }

  List<OnlineTrackResult> _instantLocalMatches(
    String query, {
    required SearchPersonalProfile profile,
    required String? learnedKey,
    required int? accountId,
  }) {
    if (accountId == null) {
      return const <OnlineTrackResult>[];
    }
    try {
      final List<Track> localTracks =
          ref.read(allAccountTracksProvider(accountId)).value ??
          const <Track>[];
      if (localTracks.isEmpty) {
        return const <OnlineTrackResult>[];
      }
      final List<OnlineTrackResult> candidates = <OnlineTrackResult>[];
      for (final Track t in localTracks) {
        final String provider =
            (t.sourceProvider?.trim().isNotEmpty ?? false)
            ? t.sourceProvider!.trim()
            : OnlineSourceProviders.directUrl;
        final String url = (t.sourceUrl?.trim().isNotEmpty ?? false)
            ? t.sourceUrl!.trim()
            : t.remoteFileId;
        final int popRank = provider == OnlineSourceProviders.jiosaavn
            ? (t.isFavorite ? 25000000 : (t.playCount > 0 ? 5000000 : 1000000))
            : (t.isFavorite
                  ? 750000
                  : (t.playCount * 40000).clamp(150000, 700000));
        candidates.add(
          OnlineTrackResult(
            providerId: provider,
            remoteId: t.remoteFileId,
            title: t.title,
            artist: t.artist,
            album: t.album,
            durationMs: t.durationMs,
            encryptedMediaUrl: url,
            artworkUrl: t.artworkUrl,
            popularityRank: popRank,
          ),
        );
      }
      return StrictQueryRelevanceFilter.filterMergeAndRank(
        query,
        candidates,
        personalProfile: profile,
        learnedTrackKey: learnedKey,
      ).take(6).toList(growable: false);
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  List<OnlineTrackResult> _mergeInstantAndOnline({
    required String query,
    required List<OnlineTrackResult> instantLocal,
    required List<OnlineTrackResult> onlineItems,
    required SearchPersonalProfile profile,
    required String? learnedKey,
  }) {
    if (instantLocal.isEmpty) {
      return onlineItems;
    }
    if (onlineItems.isEmpty) {
      return instantLocal;
    }
    final Set<String> seenDedupe = onlineItems
        .map(StrictQueryRelevanceFilter.dedupeKey)
        .toSet();
    final Set<String> seenCanonical = onlineItems
        .map(
          (OnlineTrackResult t) =>
              SearchQueryAnalyzer.canonicalTrackKey(t.title, t.artist),
        )
        .where((String k) => k.isNotEmpty)
        .toSet();
    final List<OnlineTrackResult> combined = <OnlineTrackResult>[
      ...onlineItems,
    ];
    for (final OnlineTrackResult local in instantLocal) {
      final String dk = StrictQueryRelevanceFilter.dedupeKey(local);
      final String ck = SearchQueryAnalyzer.canonicalTrackKey(
        local.title,
        local.artist,
      );
      if (seenDedupe.contains(dk) ||
          (ck.isNotEmpty && seenCanonical.contains(ck))) {
        continue;
      }
      combined.add(local);
    }
    return StrictQueryRelevanceFilter.filterMergeAndRank(
      query,
      combined,
      personalProfile: profile,
      learnedTrackKey: learnedKey,
    );
  }

  /// Updates the active query and triggers `100ms` live suggestions plus
  /// `0ms` instant local hits and `150ms` progressive playable results at `>= 2` chars.
  void setQuery(String rawQuery, {int? accountId}) {
    if (accountId != null) {
      _lastAccountId = accountId;
    }
    final String trimmed = rawQuery.trim();
    final int queryGeneration = ++_searchGeneration;
    _suggestDebounce?.cancel();
    _searchDebounce?.cancel();
    _progressiveSubscription?.cancel();
    _progressiveSubscription = null;

    if (trimmed.length < 2) {
      state = OnlineSearchState(
        query: rawQuery,
        sourceFilter: state.sourceFilter,
        categoryFilter: state.categoryFilter,
        showSuggestions: false,
      );
      return;
    }

    final personalization = _readPersonalization(
      trimmed,
      accountId: accountId,
    );
    final List<OnlineTrackResult> instantLocal = _instantLocalMatches(
      trimmed,
      profile: personalization.profile,
      learnedKey: personalization.learnedKey,
      accountId: personalization.accountId,
    );

    state = state.copyWith(
      query: rawQuery,
      isLoading: instantLocal.isEmpty,
      isPartialRefreshing: instantLocal.isNotEmpty,
      isLoadingMore: false,
      suggestions: const <String>[],
      results: instantLocal,
      artists: const <OnlineArtistHighlight>[],
      albums: const <OnlineAlbumHighlight>[],
      total: instantLocal.length,
      clearCorrectedQuery: true,
      showSuggestions: false,
      page: 1,
      hasMore: false,
      clearError: true,
      clearLoadMoreError: true,
      isNetworkError: false,
      serversUnreachable: false,
    );

    final int genSnapshot = queryGeneration;
    _suggestDebounce = Timer(_suggestDebounceDelay, () async {
      try {
        final OnlineSuggestionBundle bundle = await ref
            .read(onlineMusicProvider)
            .fetchSuggestionBundle(trimmed);
        if (!ref.mounted ||
            state.query.trim() != trimmed ||
            _searchGeneration != genSnapshot) {
          return;
        }
        state = state.copyWith(
          suggestions: bundle.suggestions,
          correctedQuery: state.correctedQuery ?? bundle.correctedQuery,
        );
      } catch (_) {}
    });

    final OnlineSearchSourceFilter filter = state.sourceFilter;
    _searchDebounce = Timer(_searchDebounceDelay, () {
      _executeSearch(
        trimmed,
        sourceFilter: filter,
        requestGeneration: queryGeneration,
        instantLocal: instantLocal,
      );
    });
  }

  /// Executes a progressive page-1 search immediately (keyboard submit/Retry).
  Future<void> submitNow([String? overrideQuery, int? accountId]) async {
    if (accountId != null) {
      _lastAccountId = accountId;
    }
    _suggestDebounce?.cancel();
    _searchDebounce?.cancel();
    final int queryGeneration = ++_searchGeneration;
    final String target = (overrideQuery ?? state.query).trim();
    if (target.isEmpty) {
      _progressiveSubscription?.cancel();
      _progressiveSubscription = null;
      state = OnlineSearchState(sourceFilter: state.sourceFilter);
      return;
    }

    final personalization = _readPersonalization(
      target,
      accountId: accountId,
    );
    final List<OnlineTrackResult> instantLocal = _instantLocalMatches(
      target,
      profile: personalization.profile,
      learnedKey: personalization.learnedKey,
      accountId: personalization.accountId,
    );

    state = state.copyWith(
      query: overrideQuery ?? state.query,
      isLoading: instantLocal.isEmpty,
      isPartialRefreshing: instantLocal.isNotEmpty,
      isLoadingMore: false,
      showSuggestions: false,
      page: 1,
      hasMore: false,
      clearError: true,
      clearLoadMoreError: true,
      isNetworkError: false,
      results: instantLocal,
      artists: const <OnlineArtistHighlight>[],
      albums: const <OnlineAlbumHighlight>[],
      total: instantLocal.length,
    );
    await _executeSearch(
      target,
      sourceFilter: state.sourceFilter,
      requestGeneration: queryGeneration,
      instantLocal: instantLocal,
    );
  }

  /// Tapping a suggestion or query chip runs search immediately.
  Future<void> selectSuggestion(String suggestion) {
    return submitNow(suggestion);
  }

  /// Hides the live autocomplete dropdown without clearing search results.
  void dismissSuggestions() {
    if (state.showSuggestions) {
      state = state.copyWith(showSuggestions: false);
    }
  }

  /// Appends the next page of search results when `hasMore` is `true` without
  /// resetting existing items or scroll position.
  Future<void> loadMore() async {
    final String trimmed = state.query.trim();
    if (trimmed.isEmpty ||
        state.isLoading ||
        state.isLoadingMore ||
        !state.hasMore) {
      return;
    }

    final int generation = _searchGeneration;
    final int nextPage = state.page + 1;
    final OnlineSearchSourceFilter activeFilter = state.sourceFilter;

    state = state.copyWith(isLoadingMore: true, clearLoadMoreError: true);

    try {
      final OnlineSearchPage resultPage = await ref
          .read(onlineMusicProvider)
          .searchSongs(
            trimmed,
            page: nextPage,
            limit: defaultPageLimit,
            sourceFilter: activeFilter,
          );
      if (!ref.mounted || generation != _searchGeneration) {
        return;
      }

      final Map<String, OnlineTrackResult> mergedById =
          <String, OnlineTrackResult>{
            for (final OnlineTrackResult item in state.results)
              '${item.providerId}:${item.remoteId}': item,
          };
      for (final OnlineTrackResult item in resultPage.items) {
        mergedById.putIfAbsent(
          '${item.providerId}:${item.remoteId}',
          () => item,
        );
      }

      final List<OnlineTrackResult> merged =
          List<OnlineTrackResult>.unmodifiable(mergedById.values);
      final int effectiveTotal = resultPage.total > merged.length
          ? resultPage.total
          : merged.length;

      state = state.copyWith(
        isLoadingMore: false,
        results: merged,
        page: resultPage.page,
        hasMore: resultPage.hasMore,
        total: effectiveTotal,
        clearLoadMoreError: true,
      );
    } on OnlineMusicException catch (error) {
      if (!ref.mounted || generation != _searchGeneration) {
        return;
      }
      state = state.copyWith(
        isLoadingMore: false,
        loadMoreError: error.message,
      );
    } catch (error) {
      if (!ref.mounted || generation != _searchGeneration) {
        return;
      }
      state = state.copyWith(
        isLoadingMore: false,
        loadMoreError: 'Could not load more songs: $error',
      );
    }
  }

  /// Clears the search input and results cleanly.
  void clear() {
    _suggestDebounce?.cancel();
    _searchDebounce?.cancel();
    _progressiveSubscription?.cancel();
    _progressiveSubscription = null;
    _searchGeneration += 1;
    state = OnlineSearchState(sourceFilter: state.sourceFilter);
  }

  void _prewarmTopSearchHits(List<OnlineTrackResult> items) {
    if (items.isEmpty) {
      return;
    }
    try {
      final CloudProviderType cloudType =
          ref.read(authSessionProvider).value?.cloudType ??
          CloudProviderType.localDevice;
      final List<PlayableTrack> candidates = items
          .where(
            (OnlineTrackResult item) =>
                item.providerId != OnlineSourceProviders.deezer &&
                item.providerId != OnlineSourceProviders.itunes &&
                item.providerId != OnlineSourceProviders.musicBrainz,
          )
          .take(4)
          .map(
            (OnlineTrackResult item) =>
                onlineResultToPlayableTrack(item, cloudType: cloudType),
          )
          .toList(growable: false);
      ref
          .read(playbackControllerProvider.notifier)
          .prewarmTracks(candidates, maxCount: 4);
    } catch (_) {
      // Pre-warming is strictly best-effort and safe when playback isn't wired.
    }
  }

  Future<void> _executeSearch(
    String query, {
    required OnlineSearchSourceFilter sourceFilter,
    required int requestGeneration,
    List<OnlineTrackResult> instantLocal = const <OnlineTrackResult>[],
  }) async {
    if (requestGeneration != _searchGeneration) return;
    final int generation = requestGeneration;
    final StreamSubscription<OnlineSearchPage>? previousSub =
        _progressiveSubscription;
    _progressiveSubscription = null;
    if (previousSub != null) {
      unawaited(previousSub.cancel());
    }

    final personalization = _readPersonalization(query);
    final OnlineMusicProvider provider = ref.read(onlineMusicProvider);
    final Completer<void> done = Completer<void>();
    final Stream<OnlineSearchPage> stream =
        provider is AggregatedOnlineMusicProvider
        ? provider.searchSongsProgressive(
            query,
            page: 1,
            limit: defaultPageLimit,
            sourceFilter: sourceFilter,
            personalProfile: personalization.profile,
            learnedTrackKey: personalization.learnedKey,
          )
        : provider.searchSongsProgressive(
            query,
            page: 1,
            limit: defaultPageLimit,
            sourceFilter: sourceFilter,
          );

    _progressiveSubscription = stream.listen(
      (OnlineSearchPage page) {
        if (!ref.mounted || generation != _searchGeneration) {
          return;
        }
        final List<OnlineTrackResult> mergedResults = _mergeInstantAndOnline(
          query: page.correctedQuery ?? query,
          instantLocal: instantLocal,
          onlineItems: page.items,
          profile: personalization.profile,
          learnedKey: personalization.learnedKey,
        );
        final bool keepOfflineLocalErrorSuppression =
            page.serversUnreachable && instantLocal.isNotEmpty;
        state = state.copyWith(
          isLoading: false,
          isPartialRefreshing: page.isPartial,
          isLoadingMore: false,
          showSuggestions: false,
          results: mergedResults,
          artists: page.artists.isNotEmpty || !page.isPartial
              ? page.artists
              : state.artists,
          albums: page.albums.isNotEmpty || !page.isPartial
              ? page.albums
              : state.albums,
          correctedQuery: page.correctedQuery ?? state.correctedQuery,
          page: page.page,
          hasMore: page.hasMore,
          total: mergedResults.length > page.total
              ? mergedResults.length
              : page.total,
          clearError:
              page.serversUnreachable == false ||
              keepOfflineLocalErrorSuppression,
          errorMessage:
              (page.serversUnreachable && !keepOfflineLocalErrorSuppression)
              ? "Couldn't reach music servers — Retry"
              : null,
          clearLoadMoreError: true,
          isNetworkError:
              page.serversUnreachable && !keepOfflineLocalErrorSuppression,
          serversUnreachable:
              page.serversUnreachable && !keepOfflineLocalErrorSuppression,
        );
        if (mergedResults.isNotEmpty) {
          _prewarmTopSearchHits(mergedResults);
        }
      },
      onError: (Object error) {
        if (!ref.mounted || generation != _searchGeneration) {
          if (!done.isCompleted) {
            done.complete();
          }
          return;
        }
        final bool isNet =
            (error is OnlineMusicException && error.isNetworkError) ||
            error.toString().toLowerCase().contains('timeout') ||
            error.toString().toLowerCase().contains('socket');
        final String rawMsg = error is OnlineMusicException
            ? error.message
            : '';
        final String message =
            (isNet ||
                rawMsg.toLowerCase().contains('timeout') ||
                rawMsg.trim().isEmpty)
            ? "Couldn't reach music servers — Retry"
            : rawMsg;
        state = state.copyWith(
          isLoading: false,
          isPartialRefreshing: false,
          isLoadingMore: false,
          showSuggestions: false,
          results: const <OnlineTrackResult>[],
          artists: const <OnlineArtistHighlight>[],
          albums: const <OnlineAlbumHighlight>[],
          page: 1,
          hasMore: false,
          total: 0,
          errorMessage: message,
          clearLoadMoreError: true,
          isNetworkError: isNet,
          serversUnreachable: isNet,
        );
        if (!done.isCompleted) {
          done.complete();
        }
      },
      onDone: () {
        if (ref.mounted && generation == _searchGeneration) {
          state = state.copyWith(isLoading: false, isPartialRefreshing: false);
        }
        if (!done.isCompleted) {
          done.complete();
        }
      },
      cancelOnError: true,
    );

    return done.future;
  }
}

/// Provides reactive [OnlineSearchState] for the Search tab.
final NotifierProvider<OnlineSearchController, OnlineSearchState>
onlineSearchControllerProvider =
    NotifierProvider<OnlineSearchController, OnlineSearchState>(
      OnlineSearchController.new,
    );

/// Converts an [OnlineTrackResult] to a [PlayableTrack] for immediate playback
/// without forcing the user to save the track first.
PlayableTrack onlineResultToPlayableTrack(
  OnlineTrackResult result, {
  required CloudProviderType cloudType,
  Track? savedTrack,
}) {
  if (savedTrack != null &&
      savedTrack.remoteFileId == LibraryRepository.onlineRemoteFileId(result)) {
    return PlayableTrack.fromTrack(savedTrack);
  }
  final int ephemeralId = -((result.remoteId.hashCode.abs() % 100000000) + 1);
  return PlayableTrack(
    trackId: ephemeralId,
    cloudType: cloudType,
    remoteFileId: LibraryRepository.onlineRemoteFileId(result),
    title: result.title,
    artist: result.artist,
    album: result.album,
    durationMs: result.durationMs,
    mimeType: 'audio/mp4',
    sourceType: TrackSourceTypes.online,
    sourceProvider: result.providerId,
    sourceUrl: result.encryptedMediaUrl,
    artworkUrl: result.artworkUrl,
    language: result.language,
  );
}
