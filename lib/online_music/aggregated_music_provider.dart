import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;

import '../../core/audio_metadata/audio_tag_parser.dart';
import '../../stream_links/stream_link_models.dart';
import 'deezer/deezer_music_provider.dart';
import 'itunes/itunes_music_provider.dart';
import 'lyrics/lrclib_lyrics_service.dart';
import 'musicbrainz/musicbrainz_provider.dart';
import 'newpipe/newpipe_music_provider.dart';
import 'online_music_models.dart';
import 'online_music_provider.dart';
import 'search_query_analyzer.dart';
import 'strict_query_relevance_filter.dart';
import 'shared_http_client.dart';
import 'track_language_detector.dart';
import 'verified_track_matcher.dart';
import 'youtube/youtube_online_music_provider.dart';
import 'ytmusic/yt_music_provider.dart';

/// Multi-source [ProgressiveOnlineMusicProvider] &
/// [DiscoverableOnlineMusicProvider] combining YouTube Music, Deezer, iTunes,
/// JioSaavn, Audius, MusicBrainz, and YouTube behind:
/// - **Progressive First-Byte Streaming** (`6000ms` per-provider timeout,
///   silent per-catalog timeout recovery — zero raw `TimeoutException` leakage),
/// - **0ms RAM LRU Query, Suggestion & Trending Caching**,
/// - **Original-Artist-First Relevance Ranking & Cross-Catalog Dedup**,
/// - **LRCLIB Lyric-Snippet Fallback** when direct matches are sparse, and
/// - **Duration + Artist Audio Lock (±8s)** across Direct JioSaavn → YTMusic →
///   YouTube/Audius fallback.
class AggregatedOnlineMusicProvider
    implements
        ProgressiveOnlineMusicProvider,
        DiscoverableOnlineMusicProvider,
        RadioCapableOnlineMusicProvider,
        TrackAwareOnlineStreamProvider {
  /// Creates an [AggregatedOnlineMusicProvider].
  AggregatedOnlineMusicProvider({
    required OnlineMusicProvider jioSaavnProvider,
    required YouTubeOnlineMusicProvider youTubeProvider,
    ITunesMusicProvider? iTunesProvider,
    OnlineMusicProvider? audiusProvider,
    YtMusicProvider? ytMusicProvider,
    DeezerMusicProvider? deezerProvider,
    MusicBrainzProvider? musicBrainzProvider,
    NewPipeMusicProvider? newPipeProvider,
    this.lyricsService,
    this.providerTimeout = const Duration(milliseconds: 4000),
    this.cacheTtl = const Duration(minutes: 10),
    DateTime Function()? nowProvider,
  }) : _jioSaavn = jioSaavnProvider,
       _youTube = youTubeProvider,
       _iTunes = iTunesProvider,
       _audius = audiusProvider,
       _ytMusic = ytMusicProvider,
       _deezer = deezerProvider,
       _musicBrainz = musicBrainzProvider,
       _newPipe = newPipeProvider,
       _nowProvider = nowProvider ?? DateTime.now;

  static const Set<String> _directAudioExtensions = <String>{
    '.mp3',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wav',
    '.flac',
  };

  final OnlineMusicProvider _jioSaavn;
  final YouTubeOnlineMusicProvider _youTube;
  final ITunesMusicProvider? _iTunes;
  final OnlineMusicProvider? _audius;
  final YtMusicProvider? _ytMusic;
  final DeezerMusicProvider? _deezer;
  final MusicBrainzProvider? _musicBrainz;
  final NewPipeMusicProvider? _newPipe;
  final LrclibLyricsService? lyricsService;
  final Duration providerTimeout;
  final Duration cacheTtl;
  final DateTime Function() _nowProvider;

  static const int _maxBridgeEntries = 96;
  static const int _maxSearchCacheEntries = 60;
  static const int _maxSuggestCacheEntries = 60;

  final LinkedHashMap<String, OnlineTrackResult> _catalogBridgeCache =
      LinkedHashMap<String, OnlineTrackResult>();
  final LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>
  _searchCache =
      LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>();
  final LinkedHashMap<
    String,
    ({OnlineSuggestionBundle bundle, DateTime expiresAt})
  >
  _suggestCache =
      LinkedHashMap<
        String,
        ({OnlineSuggestionBundle bundle, DateTime expiresAt})
      >();
  ({List<OnlineTrackResult> items, DateTime expiresAt})? _trendingCache;
  final Set<Timer> _activeTimers = <Timer>{};
  bool _isClosed = false;

  Duration get _searchAttemptTimeout {
    final int requestedMs = providerTimeout.inMilliseconds;
    final int attemptMs = requestedMs <= 1
        ? requestedMs
        : ((requestedMs * 7) ~/ 10);
    return Duration(milliseconds: attemptMs.clamp(1, 2800));
  }

  Future<T> _withCancelableTimeout<T>(Future<T> future, [Duration? timeout]) {
    final Duration effectiveTimeout = timeout ?? providerTimeout;
    if (_isClosed) {
      return Future<T>.error(
        TimeoutException('Provider closed', effectiveTimeout),
      );
    }
    final Completer<T> completer = Completer<T>();
    late final Timer timer;
    timer = Timer(effectiveTimeout, () {
      _activeTimers.remove(timer);
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('Provider timed out', effectiveTimeout),
        );
      }
    });
    _activeTimers.add(timer);
    future.then(
      (T value) {
        timer.cancel();
        _activeTimers.remove(timer);
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        timer.cancel();
        _activeTimers.remove(timer);
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    return completer.future;
  }

  @override
  String get providerId => 'aggregated';

  /// Whether [uri] points directly to a supported HTTPS/HTTP audio file URL.
  static bool isDirectAudioUrl(Uri uri) {
    if (!(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.trim().isEmpty) {
      return false;
    }
    final String lowerPath = uri.path.toLowerCase();
    for (final String ext in _directAudioExtensions) {
      if (lowerPath.endsWith(ext)) {
        return true;
      }
    }
    return false;
  }

  /// Parses a direct HTTPS/HTTP audio link (`.mp3`, `.m4a`, `.aac`, `.ogg`, etc.)
  /// into an [OnlineTrackResult].
  static OnlineTrackResult parseDirectAudioTrack(Uri uri) {
    final String lastSegment = uri.pathSegments.isNotEmpty
        ? Uri.decodeComponent(uri.pathSegments.last)
        : 'Online Audio Stream';
    final ParsedAudioMetadata meta = AudioTagParser.parseFromFileName(
      lastSegment,
    );
    final String rawUrl = uri.toString();
    final String remoteId = _stableUrlId(rawUrl);

    return OnlineTrackResult(
      providerId: OnlineSourceProviders.directUrl,
      remoteId: remoteId,
      title: meta.title,
      encryptedMediaUrl: rawUrl,
      artist: meta.artist,
    );
  }

  static String _stableUrlId(String raw) {
    int hash = 0x811c9dc5;
    for (final int codeUnit in raw.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return 'url_${hash.toRadixString(16)}';
  }

  @override
  Stream<OnlineSearchPage> searchSongsProgressive(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
    SearchPersonalProfile? personalProfile,
    String? learnedTrackKey,
  }) async* {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      yield OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
      return;
    }

    final AnalyzedSearchQuery analyzed = SearchQueryAnalyzer.analyze(trimmed);
    final String normalizedQuery = _normalizeSearchQuery(trimmed);
    final String cacheKey =
        '$normalizedQuery::p$page::l$limit::${sourceFilter.name}';
    final DateTime now = _nowProvider().toUtc();
    final ({OnlineSearchPage page, DateTime expiresAt})? cached =
        _searchCache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        // Re-insert at tail for true LRU eviction order.
        _searchCache.remove(cacheKey);
        _searchCache[cacheKey] = cached;
        final bool hasPersonalization =
            (personalProfile != null && !personalProfile.isEmpty) ||
            (learnedTrackKey != null && learnedTrackKey.isNotEmpty);
        if (hasPersonalization && cached.page.items.isNotEmpty) {
          final String rankQuery = cached.page.correctedQuery ?? trimmed;
          final List<OnlineTrackResult> reranked =
              StrictQueryRelevanceFilter.filterMergeAndRank(
                rankQuery,
                cached.page.items,
                personalProfile: personalProfile,
                learnedTrackKey: learnedTrackKey,
              );
          yield OnlineSearchPage(
            items: reranked,
            page: cached.page.page,
            hasMore: cached.page.hasMore,
            total: reranked.length,
            isPartial: cached.page.isPartial,
            correctedQuery: cached.page.correctedQuery,
            artists: cached.page.artists,
            albums: cached.page.albums,
            serversUnreachable: cached.page.serversUnreachable,
          );
        } else {
          yield cached.page;
        }
        return;
      }
      _searchCache.remove(cacheKey);
    }

    final bool queryJio =
        sourceFilter == OnlineSearchSourceFilter.all ||
        sourceFilter == OnlineSearchSourceFilter.jiosaavn;
    final bool queryYouTube =
        sourceFilter == OnlineSearchSourceFilter.all ||
        sourceFilter == OnlineSearchSourceFilter.youtube;
    final bool queryGlobalAndOpen =
        sourceFilter == OnlineSearchSourceFilter.all;

    final List<
      Future<({OnlineSearchPage page, String? correctedQuery})> Function()
    >
    tasks =
        <Future<({OnlineSearchPage page, String? correctedQuery})> Function()>[
          if (queryGlobalAndOpen && _newPipe != null && page == 1)
            () async => (
              page: await _withCancelableTimeout(
                _newPipe.searchSongs(trimmed, page: 1, limit: 20),
                _searchAttemptTimeout,
              ),
              correctedQuery: null,
            ),
          if (queryGlobalAndOpen && _ytMusic != null && page == 1)
            () async {
              final res = await _withCancelableTimeout(
                _ytMusic.searchSongs(trimmed),
                _searchAttemptTimeout,
              );
              return (
                page: OnlineSearchPage(
                  items: res.tracks,
                  page: 1,
                  hasMore: false,
                  total: res.tracks.length,
                ),
                correctedQuery: res.correctedQuery,
              );
            },
          if (queryGlobalAndOpen && _deezer != null && page == 1)
            () async {
              final List<OnlineTrackResult> items =
                  await _withCancelableTimeout(
                    _deezer.searchSongs(trimmed, limit: 25),
                    _searchAttemptTimeout,
                  );
              return (
                page: OnlineSearchPage(
                  items: items,
                  page: 1,
                  hasMore: false,
                  total: items.length,
                ),
                correctedQuery: null,
              );
            },
          if (queryGlobalAndOpen && _iTunes != null)
            () async => (
              page: await _withCancelableTimeout(
                _iTunes.searchSongs(trimmed, page: page, limit: 25),
                _searchAttemptTimeout,
              ),
              correctedQuery: null,
            ),
          if (queryJio)
            () async => (
              page: await _withCancelableTimeout(
                _jioSaavn.searchSongs(trimmed, page: page, limit: limit),
                _searchAttemptTimeout,
              ),
              correctedQuery: null,
            ),
          if (queryGlobalAndOpen && _audius != null)
            () async => (
              page: await _withCancelableTimeout(
                _audius.searchSongs(trimmed, page: page, limit: 15),
                _searchAttemptTimeout,
              ),
              correctedQuery: null,
            ),
          if (queryYouTube)
            () async => (
              page: await _withCancelableTimeout(
                _youTube.searchSongs(trimmed, page: page, limit: limit),
                _searchAttemptTimeout,
              ),
              correctedQuery: null,
            ),
        ];

    if (tasks.isEmpty) {
      yield OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
      return;
    }

    final StreamController<OnlineSearchPage> controller =
        StreamController<OnlineSearchPage>();
    final List<OnlineTrackResult> accumulated = <OnlineTrackResult>[];
    final List<OnlineTrackResult> lyricMatched = <OnlineTrackResult>[];
    int pending = tasks.length;
    int successCount = 0;
    bool hasMoreAny = false;
    String? detectedCorrection;
    String effectiveRankingQuery = trimmed;
    bool promoteLyricHits = false;
    void emitProgress({
      required bool isPartial,
      bool serversUnreachable = false,
    }) {
      if (controller.isClosed) {
        return;
      }
      final List<OnlineTrackResult> ranked =
          StrictQueryRelevanceFilter.filterMergeAndRank(
                effectiveRankingQuery,
                accumulated,
                personalProfile: personalProfile,
                learnedTrackKey: learnedTrackKey,
              )
              .map(StrictQueryRelevanceFilter.cleanStudioTrack)
              .toList(growable: false);
      final List<OnlineTrackResult> filtered;
      if (lyricMatched.isEmpty) {
        filtered = ranked;
      } else {
        final Set<String> seenKeys = <String>{};
        final List<OnlineTrackResult> cleanOfficial = <OnlineTrackResult>[];
        final List<OnlineTrackResult> tier3Remixes = <OnlineTrackResult>[];
        final List<OnlineTrackResult> cleanLyrics = <OnlineTrackResult>[];
        for (final OnlineTrackResult rawLyric in lyricMatched) {
          final OnlineTrackResult clean =
              StrictQueryRelevanceFilter.cleanStudioTrack(rawLyric);
          final String key = StrictQueryRelevanceFilter.dedupeKey(clean);
          if (seenKeys.add(key)) {
            cleanLyrics.add(clean);
          }
        }
        if (promoteLyricHits) {
          cleanOfficial.addAll(cleanLyrics);
        }
        for (final OnlineTrackResult item in ranked) {
          final String key = StrictQueryRelevanceFilter.dedupeKey(item);
          if (promoteLyricHits && !seenKeys.add(key)) {
            continue;
          }
          if (StrictQueryRelevanceFilter.classifyTier(
                effectiveRankingQuery,
                item,
              ) ==
              SearchResultTier.derivativeRemix) {
            tier3Remixes.add(item);
          } else {
            cleanOfficial.add(item);
          }
        }
        if (!promoteLyricHits) {
          final Set<String> existingOfficialKeys = ranked
              .map(StrictQueryRelevanceFilter.dedupeKey)
              .toSet();
          for (final OnlineTrackResult lyricTrack in cleanLyrics) {
            if (existingOfficialKeys.add(
              StrictQueryRelevanceFilter.dedupeKey(lyricTrack),
            )) {
              cleanOfficial.add(lyricTrack);
            }
          }
        }
        filtered = List<OnlineTrackResult>.unmodifiable(<OnlineTrackResult>[
          ...cleanOfficial,
          ...tier3Remixes,
        ]);
      }
      final highlights = isPartial
          ? (
              artists: const <OnlineArtistHighlight>[],
              albums: const <OnlineAlbumHighlight>[],
            )
          : StrictQueryRelevanceFilter.deriveHighlights(
              filtered,
              query: effectiveRankingQuery,
            );
      final OnlineSearchPage resultPage = OnlineSearchPage(
        items: filtered,
        page: page,
        hasMore: filtered.isNotEmpty && hasMoreAny,
        total: filtered.length,
        isPartial: isPartial,
        correctedQuery: detectedCorrection,
        artists: highlights.artists,
        albums: highlights.albums,
        serversUnreachable: serversUnreachable,
      );
      if (!isPartial && filtered.isNotEmpty) {
        _putSearchCache(cacheKey, resultPage, now.add(cacheTtl));
      }
      controller.add(resultPage);
    }

    final Timer initialUiDeadline = Timer(
      const Duration(milliseconds: 2200),
      () {
        if (!controller.isClosed && pending > 0) {
          emitProgress(isPartial: true);
        }
      },
    );

    for (final task in tasks) {
      unawaited(() async {
        try {
          final partial = await retryOnceWithFreshHttpClient(task);
          successCount += 1;
          if (partial.page.hasMore) {
            hasMoreAny = true;
          }
          if (partial.correctedQuery != null &&
              partial.correctedQuery!.trim().isNotEmpty) {
            detectedCorrection ??= partial.correctedQuery!.trim();
          }
          if (partial.page.items.isNotEmpty) {
            accumulated.addAll(partial.page.items);
          }
        } catch (_) {
          // Silently absorb per-provider timeouts / socket failures so faster
          // catalogs never fail and raw TimeoutException never leaks to UI.
        } finally {
          pending -= 1;
          if (pending > 0) {
            // Stream fastest provider results immediately without waiting.
            if (accumulated.isNotEmpty) {
              emitProgress(isPartial: true);
            }
          } else {
            if (successCount == 0 && accumulated.isEmpty) {
              emitProgress(isPartial: false, serversUnreachable: true);
              if (!controller.isClosed) {
                initialUiDeadline.cancel();
                await controller.close();
              }
            } else {
              final List<OnlineTrackResult> primaryFiltered =
                  StrictQueryRelevanceFilter.filterMergeAndRank(
                    trimmed,
                    accumulated,
                    personalProfile: personalProfile,
                    learnedTrackKey: learnedTrackKey,
                  );
              final bool isExploratoryVibe =
                  analyzed.intent == SearchQueryIntent.exploratoryVibe;
              // Detect misspelled or prefix-shortened artist queries and
              // expand top official songs for that canonical artist cleanly.
              if (page == 1 &&
                  sourceFilter == OnlineSearchSourceFilter.all &&
                  !isExploratoryVibe) {
                String? canonicalArtist =
                    StrictQueryRelevanceFilter.detectLikelyCanonicalArtist(
                      trimmed,
                      accumulated,
                      correctedQuery: detectedCorrection,
                    );
                if (canonicalArtist == null && primaryFiltered.length < 6) {
                  try {
                    final OnlineSuggestionBundle bundle =
                        await _withCancelableTimeout(
                          fetchSuggestionBundle(trimmed),
                          const Duration(milliseconds: 600),
                        );
                    detectedCorrection ??= bundle.correctedQuery;
                    canonicalArtist =
                        StrictQueryRelevanceFilter.detectLikelyCanonicalArtist(
                          trimmed,
                          accumulated,
                          correctedQuery: detectedCorrection,
                          suggestions: bundle.suggestions,
                        );
                  } catch (_) {}
                }
                if (canonicalArtist != null &&
                    StrictQueryRelevanceFilter.normalize(canonicalArtist) !=
                        StrictQueryRelevanceFilter.normalize(trimmed)) {
                  detectedCorrection ??= canonicalArtist;
                  if (primaryFiltered.isNotEmpty) {
                    emitProgress(isPartial: true);
                  }
                  final int officialArtistCount = primaryFiltered
                      .where(
                        (OnlineTrackResult t) =>
                            StrictQueryRelevanceFilter.isArtistMatch(
                              canonicalArtist!,
                              t,
                            ) &&
                            StrictQueryRelevanceFilter.classifyTier(
                                  canonicalArtist,
                                  t,
                                ) ==
                                SearchResultTier.officialStudio,
                      )
                      .length;
                  if (officialArtistCount < 8) {
                    final List<OnlineTrackResult> artistHits =
                        await _searchCanonicalArtistTopSongs(canonicalArtist);
                    if (artistHits.isNotEmpty) {
                      accumulated.addAll(artistHits);
                      effectiveRankingQuery = canonicalArtist;
                    }
                  }
                } else if (detectedCorrection != null &&
                    StrictQueryRelevanceFilter.normalize(detectedCorrection!) !=
                        StrictQueryRelevanceFilter.normalize(trimmed) &&
                    !StrictQueryRelevanceFilter.hasStrongDirectMatch(
                      trimmed,
                      primaryFiltered,
                    )) {
                  final String corrected = detectedCorrection!;
                  final List<OnlineTrackResult> correctedHits =
                      await _searchCanonicalArtistTopSongs(corrected);
                  if (correctedHits.isNotEmpty) {
                    accumulated.addAll(correctedHits);
                    effectiveRankingQuery = corrected;
                  }
                } else if (primaryFiltered.length < 2 &&
                    analyzed.phonetic.isNotEmpty &&
                    analyzed.phonetic != analyzed.normalized) {
                  final List<OnlineTrackResult> phoneticHits =
                      await _searchCanonicalArtistTopSongs(analyzed.phonetic);
                  if (phoneticHits.isNotEmpty) {
                    accumulated.addAll(phoneticHits);
                  }
                }
              }
              // Expand matching movie/album tracklist from Deezer when few
              // album tracks were returned directly.
              final List<OnlineTrackResult> preAlbumFiltered =
                  StrictQueryRelevanceFilter.filterMergeAndRank(
                    effectiveRankingQuery,
                    accumulated,
                    personalProfile: personalProfile,
                    learnedTrackKey: learnedTrackKey,
                  );
              if (page == 1 &&
                  sourceFilter == OnlineSearchSourceFilter.all &&
                  !isExploratoryVibe &&
                  _deezer != null) {
                final int albumTrackCount = preAlbumFiltered
                    .where(
                      (OnlineTrackResult t) =>
                          StrictQueryRelevanceFilter.isAlbumMatch(
                            effectiveRankingQuery,
                            t,
                          ),
                    )
                    .length;
                if (albumTrackCount < 5) {
                  final List<OnlineTrackResult> expandedAlbumTracks =
                      await _expandDeezerAlbumTracks(
                        effectiveRankingQuery,
                        preAlbumFiltered,
                      );
                  if (expandedAlbumTracks.isNotEmpty) {
                    accumulated.addAll(expandedAlbumTracks);
                  }
                }
              }
              // MusicBrainz fallback if primary catalogs return sparse hits.
              final List<OnlineTrackResult> afterArtistFiltered =
                  StrictQueryRelevanceFilter.filterMergeAndRank(
                    effectiveRankingQuery,
                    accumulated,
                    personalProfile: personalProfile,
                    learnedTrackKey: learnedTrackKey,
                  );
              if (page == 1 &&
                  !isExploratoryVibe &&
                  afterArtistFiltered.length < 3 &&
                  _musicBrainz != null) {
                try {
                  final List<OnlineTrackResult> mbTracks =
                      await _withCancelableTimeout(
                        _musicBrainz.searchSongs(trimmed),
                      );
                  if (mbTracks.isNotEmpty) {
                    accumulated.addAll(mbTracks);
                  }
                } catch (_) {}
              }
              // Dual-engine lyric snippet bridging (LRCLIB + YT Music lyrics)
              // when direct matches are sparse or 3+ word lyric phrase is queried.
              final int wordCount = analyzed.meaningfulTokens.isNotEmpty
                  ? analyzed.meaningfulTokens.length
                  : trimmed.split(RegExp(r'\s+')).length;
              final bool topIsOfficialStudio =
                  afterArtistFiltered.isNotEmpty &&
                  StrictQueryRelevanceFilter.isOfficialStudioSource(
                    afterArtistFiltered.first,
                  );
              final bool hasStrongDirect =
                  StrictQueryRelevanceFilter.hasStrongDirectMatch(
                    effectiveRankingQuery,
                    afterArtistFiltered,
                  ) &&
                  (analyzed.intent != SearchQueryIntent.lyricSnippet ||
                      topIsOfficialStudio);
              if (page == 1 &&
                  !isExploratoryVibe &&
                  (analyzed.intent == SearchQueryIntent.lyricSnippet ||
                      (wordCount >= 2 && afterArtistFiltered.length < 3) ||
                      (wordCount >= 3 && !hasStrongDirect))) {
                if (afterArtistFiltered.isNotEmpty) {
                  emitProgress(isPartial: true);
                }
                final List<OnlineTrackResult> lyricHits =
                    await _searchByLyricFallback(trimmed);
                if (lyricHits.isNotEmpty) {
                  promoteLyricHits = !hasStrongDirect;
                  lyricMatched.addAll(lyricHits);
                }
              }
              emitProgress(isPartial: false);
              if (!controller.isClosed) {
                initialUiDeadline.cancel();
                await controller.close();
              }
            }
          }
        }
      }());
    }

    yield* controller.stream;
  }

  static String _normalizeSearchQuery(String query) =>
      query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Future<List<OnlineTrackResult>> _searchCanonicalArtistTopSongs(
    String artistName,
  ) async {
    final Duration fastWindow = Duration(
      milliseconds: _searchAttemptTimeout.inMilliseconds.clamp(1, 1800),
    );
    final List<Future<List<OnlineTrackResult>>> lookups =
        <Future<List<OnlineTrackResult>>>[
          () async {
            try {
              final OnlineSearchPage jio = await _withCancelableTimeout(
                _jioSaavn.searchSongs(artistName, limit: 15),
                fastWindow,
              );
              return jio.items;
            } catch (_) {
              return const <OnlineTrackResult>[];
            }
          }(),
          if (_deezer != null)
            () async {
              try {
                return await _withCancelableTimeout(
                  _deezer.searchSongs(artistName, limit: 12),
                  fastWindow,
                );
              } catch (_) {
                return const <OnlineTrackResult>[];
              }
            }(),
          if (_ytMusic != null)
            () async {
              try {
                final res = await _withCancelableTimeout(
                  _ytMusic.searchSongs(artistName),
                  fastWindow,
                );
                return res.tracks;
              } catch (_) {
                return const <OnlineTrackResult>[];
              }
            }(),
          if (_iTunes != null)
            () async {
              try {
                final OnlineSearchPage it = await _withCancelableTimeout(
                  _iTunes.searchSongs(artistName, limit: 12),
                  fastWindow,
                );
                return it.items;
              } catch (_) {
                return const <OnlineTrackResult>[];
              }
            }(),
        ];
    final List<List<OnlineTrackResult>> batches = await Future.wait(lookups);
    return batches
        .expand((List<OnlineTrackResult> b) => b)
        .toList(growable: false);
  }

  Future<List<OnlineTrackResult>> _expandDeezerAlbumTracks(
    String query,
    List<OnlineTrackResult> existing,
  ) async {
    final DeezerMusicProvider? deezer = _deezer;
    if (deezer == null) {
      return const <OnlineTrackResult>[];
    }
    try {
      String? targetAlbumId;
      for (final OnlineTrackResult item in existing) {
        if (item.providerId == OnlineSourceProviders.deezer &&
            item.albumId != null &&
            RegExp(r'^\d+$').hasMatch(item.albumId!.trim()) &&
            StrictQueryRelevanceFilter.isAlbumMatch(query, item)) {
          targetAlbumId = item.albumId!.trim();
          break;
        }
      }
      if (targetAlbumId == null) {
        final List<({String id, String title, String? artist})> albums =
            await _withCancelableTimeout(
              deezer.searchAlbums(query, limit: 2),
              const Duration(milliseconds: 900),
            );
        for (final album in albums) {
          final OnlineTrackResult probe = OnlineTrackResult(
            providerId: OnlineSourceProviders.deezer,
            remoteId: 'alb-${album.id}',
            title: '',
            album: album.title,
            artist: album.artist,
            encryptedMediaUrl: '',
          );
          if (StrictQueryRelevanceFilter.isAlbumMatch(query, probe)) {
            targetAlbumId = album.id;
            break;
          }
        }
      }
      if (targetAlbumId == null) {
        return const <OnlineTrackResult>[];
      }
      return await _withCancelableTimeout(
        deezer.fetchAlbumTracks(targetAlbumId),
        const Duration(milliseconds: 1100),
      );
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  Future<List<OnlineTrackResult>> _searchByLyricFallback(String snippet) async {
    final LrclibLyricsService? lyrics = lyricsService;
    if (lyrics == null && _ytMusic == null && _newPipe == null) {
      return const <OnlineTrackResult>[];
    }
    try {
      final Future<List<({String trackName, String artistName})>> lrclibFuture =
          lyrics != null
              ? _withCancelableTimeout(
                  lyrics.searchByLyricSnippet(snippet, limit: 3),
                  const Duration(milliseconds: 1100),
                ).catchError(
                  (_) => const <({String trackName, String artistName})>[],
                )
              : Future<List<({String trackName, String artistName})>>.value(
                  const <({String trackName, String artistName})>[],
                );

      final Future<List<OnlineTrackResult>> ytLyricFuture = () async {
        final String lyricQuery = '$snippet lyrics';
        final List<Future<List<OnlineTrackResult>>> ytTasks =
            <Future<List<OnlineTrackResult>>>[
              if (_ytMusic != null)
                _withCancelableTimeout(
                  _ytMusic.searchSongs(lyricQuery),
                  const Duration(milliseconds: 1100),
                ).then((res) => res.tracks).catchError(
                  (_) => const <OnlineTrackResult>[],
                ),
              if (_newPipe != null)
                _withCancelableTimeout(
                  _newPipe.searchSongs(lyricQuery, page: 1, limit: 6),
                  const Duration(milliseconds: 1100),
                ).then((res) => res.items).catchError(
                  (_) => const <OnlineTrackResult>[],
                ),
            ];
        if (ytTasks.isEmpty) {
          return const <OnlineTrackResult>[];
        }
        final List<List<OnlineTrackResult>> ytBatches = await Future.wait(
          ytTasks,
        );
        return ytBatches
            .expand((List<OnlineTrackResult> b) => b)
            .toList(growable: false);
      }();

      final List<Object> dual = await _withCancelableTimeout(
        Future.wait<Object>(<Future<Object>>[lrclibFuture, ytLyricFuture]),
        const Duration(milliseconds: 1200),
      );
      final List<({String trackName, String artistName})> lrclibHits =
          dual[0] as List<({String trackName, String artistName})>;
      final List<OnlineTrackResult> rawYtHits =
          dual[1] as List<OnlineTrackResult>;

      final List<({String trackName, String artistName})> combinedHits =
          <({String trackName, String artistName})>[...lrclibHits];
      final List<OnlineTrackResult> fallbackYtStudioHits =
          <OnlineTrackResult>[];
      final Set<String> seenPairs = lrclibHits
          .map(
            (h) => SearchQueryAnalyzer.canonicalTrackKey(
              h.trackName,
              h.artistName,
            ),
          )
          .toSet();

      for (final OnlineTrackResult yt in rawYtHits) {
        if (StrictQueryRelevanceFilter.isJunkNonSongUpload(snippet, yt) ||
            StrictQueryRelevanceFilter.classifyTier(snippet, yt) ==
                SearchResultTier.derivativeRemix) {
          continue;
        }
        final OnlineTrackResult cleaned =
            StrictQueryRelevanceFilter.cleanStudioTrack(yt);
        final String strippedTitle = cleaned.title
            .replaceAll(
              RegExp(
                r'\s*[-|]\s*(?:lyrics?|lyrical|full\s*song|official\s*(?:video|audio)|status).*$',
                caseSensitive: false,
              ),
              '',
            )
            .trim();
        final String title = strippedTitle.isNotEmpty
            ? strippedTitle
            : cleaned.title;
        final String artist = cleaned.artist?.trim() ?? '';
        final String key = SearchQueryAnalyzer.canonicalTrackKey(title, artist);
        if (key.isEmpty || !seenPairs.add(key)) {
          continue;
        }
        fallbackYtStudioHits.add(cleaned.copyWith(title: title));
        combinedHits.add((trackName: title, artistName: artist));
        if (combinedHits.length >= 4) {
          break;
        }
      }

      if (combinedHits.isEmpty) {
        return const <OnlineTrackResult>[];
      }

      final Duration lookupWindow = Duration(
        milliseconds: _searchAttemptTimeout.inMilliseconds.clamp(1, 1000),
      );
      final List<List<OnlineTrackResult>> resolved =
          await _withCancelableTimeout(
            Future.wait(
              combinedHits.take(3).map((hit) async {
                final String lookup = hit.artistName.isNotEmpty
                    ? '${hit.trackName} ${hit.artistName}'
                    : hit.trackName;
                final List<OnlineTrackResult> matches = <OnlineTrackResult>[];
                try {
                  final OnlineSearchPage jio = await _withCancelableTimeout(
                    _jioSaavn.searchSongs(lookup, limit: 4),
                    lookupWindow,
                  );
                  matches.addAll(
                    StrictQueryRelevanceFilter.filterMergeAndRank(
                      lookup,
                      jio.items,
                    ).take(2),
                  );
                } catch (_) {}
                if (matches.isEmpty && _ytMusic != null) {
                  try {
                    final res = await _withCancelableTimeout(
                      _ytMusic.searchSongs(lookup),
                      lookupWindow,
                    );
                    matches.addAll(
                      StrictQueryRelevanceFilter.filterMergeAndRank(
                        lookup,
                        res.tracks,
                      ).take(2),
                    );
                  } catch (_) {}
                }
                if (matches.isEmpty && _deezer != null) {
                  try {
                    final List<OnlineTrackResult> dz =
                        await _withCancelableTimeout(
                          _deezer.searchSongs(lookup, limit: 3),
                          lookupWindow,
                        );
                    matches.addAll(
                      StrictQueryRelevanceFilter.filterMergeAndRank(
                        lookup,
                        dz,
                      ).take(2),
                    );
                  } catch (_) {}
                }
                return matches;
              }),
            ),
            const Duration(milliseconds: 1000),
          );
      final List<OnlineTrackResult> flatResolved = resolved
          .expand((List<OnlineTrackResult> items) => items)
          .toList(growable: false);
      if (flatResolved.isNotEmpty) {
        return flatResolved;
      }
      return fallbackYtStudioHits;
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
    SearchPersonalProfile? personalProfile,
    String? learnedTrackKey,
  }) async {
    OnlineSearchPage? last;
    await for (final OnlineSearchPage emission in searchSongsProgressive(
      query,
      page: page,
      limit: limit,
      sourceFilter: sourceFilter,
      personalProfile: personalProfile,
      learnedTrackKey: learnedTrackKey,
    )) {
      last = emission;
    }
    return last ??
        OnlineSearchPage(
          items: const <OnlineTrackResult>[],
          page: page,
          hasMore: false,
          total: 0,
        );
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final String resolvedProvider = OnlineSourceProviders.normalize(
      explicitProvider: sourceProvider,
      sourceUrl: encryptedMediaUrl,
    );
    return switch (resolvedProvider) {
      OnlineSourceProviders.youtube || OnlineSourceProviders.ytMusic =>
        _youTube.resolveAudioCandidates(encryptedMediaUrl, quality),
      OnlineSourceProviders.newpipe when _newPipe != null =>
        _newPipe.resolveAudioCandidates(encryptedMediaUrl, quality),
      OnlineSourceProviders.audius when _audius != null =>
        _audius.resolveAudioCandidates(encryptedMediaUrl, quality),
      OnlineSourceProviders.itunes ||
      OnlineSourceProviders.deezer ||
      OnlineSourceProviders.musicBrainz => _resolveCatalogBridgeCandidates(
        encryptedMediaUrl,
        quality,
      ),
      OnlineSourceProviders.directUrl => <Uri>[
        _parseValidatedUri(encryptedMediaUrl),
      ],
      OnlineSourceProviders.jiosaavn => _jioSaavn.resolveAudioCandidates(
        encryptedMediaUrl,
        quality,
      ),
      _ => throw const OnlineMusicException(
        'This source provider is unavailable.',
        code: 'online_provider_missing',
      ),
    };
  }

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final String resolvedProvider = OnlineSourceProviders.normalize(
      explicitProvider: sourceProvider,
      sourceUrl: encryptedMediaUrl,
    );
    return switch (resolvedProvider) {
      OnlineSourceProviders.youtube || OnlineSourceProviders.ytMusic =>
        _youTube.resolveAudioStream(encryptedMediaUrl, quality),
      OnlineSourceProviders.newpipe when _newPipe != null =>
        _newPipe.resolveAudioStream(encryptedMediaUrl, quality),
      OnlineSourceProviders.audius when _audius != null =>
        _audius.resolveAudioStream(encryptedMediaUrl, quality),
      OnlineSourceProviders.itunes ||
      OnlineSourceProviders.deezer ||
      OnlineSourceProviders.musicBrainz =>
        (await _resolveCatalogBridgeCandidates(
          encryptedMediaUrl,
          quality,
        )).first,
      OnlineSourceProviders.directUrl => _parseValidatedUri(encryptedMediaUrl),
      OnlineSourceProviders.jiosaavn => _jioSaavn.resolveAudioStream(
        encryptedMediaUrl,
        quality,
      ),
      _ => throw const OnlineMusicException(
        'This source provider is unavailable.',
        code: 'online_provider_missing',
      ),
    };
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    final String resolvedProvider = OnlineSourceProviders.normalize(
      explicitProvider: sourceProvider,
      sourceUrl: streamToken,
    );
    if (resolvedProvider == OnlineSourceProviders.newpipe && _newPipe != null) {
      try {
        return await retryOnceWithFreshHttpClient(
          () => _newPipe.resolvePlayableStream(
            streamToken,
            quality,
            sourceProvider: resolvedProvider,
            retryStep: retryStep,
            forceRefresh: forceRefresh,
          ),
        );
      } catch (error) {
        if (_isYouTubeTarget(streamToken)) {
          return retryOnceWithFreshHttpClient(
            () => _youTube.resolvePlayableStream(
              streamToken,
              quality,
              sourceProvider: OnlineSourceProviders.youtube,
              retryStep: retryStep,
              forceRefresh: forceRefresh,
            ),
          );
        }
        rethrow;
      }
    }
    if (resolvedProvider == OnlineSourceProviders.youtube ||
        resolvedProvider == OnlineSourceProviders.ytMusic) {
      try {
        return await retryOnceWithFreshHttpClient(
          () => _youTube.resolvePlayableStream(
            streamToken,
            quality,
            sourceProvider: OnlineSourceProviders.youtube,
            retryStep: retryStep,
            forceRefresh: forceRefresh,
          ),
        );
      } catch (error) {
        if (_newPipe != null) {
          try {
            return await retryOnceWithFreshHttpClient(
              () => _newPipe.resolvePlayableStream(
                streamToken,
                quality,
                sourceProvider: OnlineSourceProviders.newpipe,
                retryStep: retryStep,
                forceRefresh: forceRefresh,
              ),
            );
          } catch (_) {}
        }
        rethrow;
      }
    }
    if (resolvedProvider == OnlineSourceProviders.audius && _audius != null) {
      return retryOnceWithFreshHttpClient(
        () => _audius.resolvePlayableStream(
          streamToken,
          quality,
          sourceProvider: resolvedProvider,
          retryStep: retryStep,
          forceRefresh: forceRefresh,
        ),
      );
    }
    if (resolvedProvider == OnlineSourceProviders.itunes ||
        resolvedProvider == OnlineSourceProviders.deezer ||
        resolvedProvider == OnlineSourceProviders.musicBrainz) {
      final OnlineTrackResult bridged = await _resolveCatalogBridgeTarget(
        streamToken,
      );
      return resolvePlayableStream(
        bridged.encryptedMediaUrl,
        quality,
        sourceProvider: bridged.providerId,
        retryStep: retryStep,
        forceRefresh: forceRefresh,
      );
    }
    if (resolvedProvider == OnlineSourceProviders.directUrl) {
      if (retryStep > 0) {
        throw const OnlineMusicException(
          'Direct audio URL has no lower bitrate fallbacks.',
          code: 'online_fallbacks_exhausted',
        );
      }
      return ResolvedAudioStream(streamUri: _parseValidatedUri(streamToken));
    }
    if (resolvedProvider != OnlineSourceProviders.jiosaavn) {
      throw const OnlineMusicException(
        'This source provider is unavailable.',
        code: 'online_provider_missing',
      );
    }
    return retryOnceWithFreshHttpClient(
      () => _jioSaavn.resolvePlayableStream(
        streamToken,
        quality,
        sourceProvider: resolvedProvider,
        retryStep: retryStep,
        forceRefresh: forceRefresh,
      ),
    );
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableTrack(
    OnlineTrackResult seed,
    AudioQualityMode quality, {
    int retryStep = 0,
    bool forceRefresh = false,
  }) {
    // Resolve only the selected source. Searching by title can return a
    // different recording even when its metadata looks similar.
    return resolvePlayableStream(
      seed.encryptedMediaUrl,
      quality,
      sourceProvider: seed.providerId,
      retryStep: retryStep,
      forceRefresh: forceRefresh,
    );
  }

  static bool _isYouTubeTarget(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri != null && YouTubeOnlineMusicProvider.extractVideoId(uri) != null) {
      return true;
    }
    return RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(trimmed);
  }

  Future<List<Uri>> _resolveCatalogBridgeCandidates(
    String token,
    AudioQualityMode quality,
  ) async {
    final OnlineTrackResult bridged = await _resolveCatalogBridgeTarget(token);
    if (bridged.providerId == OnlineSourceProviders.newpipe &&
        _newPipe != null) {
      return _newPipe.resolveAudioCandidates(
        bridged.encryptedMediaUrl,
        quality,
      );
    }
    if (bridged.providerId == OnlineSourceProviders.youtube ||
        bridged.providerId == OnlineSourceProviders.ytMusic) {
      return _youTube.resolveAudioCandidates(
        bridged.encryptedMediaUrl,
        quality,
      );
    }
    if (bridged.providerId == OnlineSourceProviders.audius && _audius != null) {
      return _audius.resolveAudioCandidates(bridged.encryptedMediaUrl, quality);
    }
    return _jioSaavn.resolveAudioCandidates(bridged.encryptedMediaUrl, quality);
  }

  Future<OnlineTrackResult> _resolveCatalogBridgeTarget(String token) async {
    final OnlineTrackResult? cached = _catalogBridgeCache[token];
    if (cached != null) return cached;
    final ({String title, String artist, int? durationMs})? parsed =
        _decodeAnyCatalogBridgeToken(token);
    if (parsed == null) {
      throw const OnlineMusicException(
        'Track descriptor missing for audio resolution.',
        code: 'invalid_bridge_token',
      );
    }
    final List<OnlineTrackResult> matches = await findAlternateSources(
      OnlineTrackResult(
        providerId: token.split('::').first,
        remoteId: 'catalog',
        title: parsed.title,
        artist: parsed.artist,
        durationMs: parsed.durationMs,
        encryptedMediaUrl: token,
      ),
      durationTolerance: const Duration(seconds: 35),
    );
    if (matches.isEmpty) {
      throw const OnlineMusicException(
        'No verified playable source was found for this track.',
        code: 'bridge_unavailable',
      );
    }
    if (_catalogBridgeCache.length >= _maxBridgeEntries) {
      _catalogBridgeCache.remove(_catalogBridgeCache.keys.first);
    }
    return _catalogBridgeCache[token] = matches.first;
  }

  static ({String title, String artist, int? durationMs})?
  _decodeAnyCatalogBridgeToken(String raw) {
    final itunes = ITunesMusicProvider.decodeBridgeToken(raw);
    if (itunes != null) return itunes;
    if (raw.startsWith('deezer::') || raw.startsWith('musicbrainz::')) {
      final List<String> parts = raw.split('::');
      if (parts.length >= 4) {
        return (
          title: parts[1].trim(),
          artist: parts[2].trim(),
          durationMs: int.tryParse(parts[3].trim()),
        );
      }
    }
    return null;
  }

  /// Fetches curated tracks for [artistName] (combining global iTunes metadata
  /// with merged full catalog search) for Artist drill-down views.
  Future<List<OnlineTrackResult>> fetchArtistCatalog(
    String artistName, {
    String? artistId,
  }) async {
    final List<OnlineTrackResult> collected = <OnlineTrackResult>[];
    if (_iTunes != null) {
      try {
        collected.addAll(
          await _iTunes.fetchArtistTracks(artistName, artistId: artistId),
        );
      } catch (_) {}
    }
    try {
      final OnlineSearchPage page = await searchSongs(artistName, limit: 25);
      collected.addAll(page.items);
    } catch (_) {}

    final String normArtist = StrictQueryRelevanceFilter.normalize(artistName);
    final List<OnlineTrackResult> scoped = collected
        .where((OnlineTrackResult t) {
          final String candidate = StrictQueryRelevanceFilter.normalize(
            t.artist ?? '',
          );
          return candidate.contains(normArtist) ||
              normArtist.contains(candidate);
        })
        .toList(growable: false);

    return StrictQueryRelevanceFilter.filterMergeAndRank(
      artistName,
      scoped.isNotEmpty ? scoped : collected,
    );
  }

  /// Fetches ordered tracks for [albumName] for Album drill-down views.
  Future<List<OnlineTrackResult>> fetchAlbumCatalog(
    String albumName, {
    String? albumId,
    String? artistName,
  }) async {
    final List<OnlineTrackResult> collected = <OnlineTrackResult>[];
    if (_deezer != null &&
        albumId != null &&
        RegExp(r'^\d+$').hasMatch(albumId.trim())) {
      try {
        collected.addAll(await _deezer.fetchAlbumTracks(albumId.trim()));
      } catch (_) {}
    }
    if (_iTunes != null && collected.isEmpty) {
      try {
        collected.addAll(
          await _iTunes.fetchAlbumTracks(
            albumName,
            albumId: albumId,
            artistName: artistName,
          ),
        );
      } catch (_) {}
    }
    if (collected.isEmpty) {
      final String q = artistName?.trim().isNotEmpty == true
          ? '$albumName $artistName'
          : albumName;
      try {
        final OnlineSearchPage page = await searchSongs(q, limit: 25);
        collected.addAll(page.items);
      } catch (_) {}
    }
    return collected;
  }

  /// Lightweight metadata enrichment for messy local MP3 filenames in Guest
  /// Mode or `"Fix Artwork & Tags"`.
  Future<OnlineTrackResult?> lookupLocalTrackMetadata(String cleanQuery) async {
    final ITunesMusicProvider? itunes = _iTunes;
    if (itunes != null) {
      final OnlineTrackResult? match = await itunes.lookupSingleBestMatch(
        cleanQuery,
      );
      if (match != null) {
        return match;
      }
    }
    if (_deezer != null) {
      try {
        final List<OnlineTrackResult> dz = await _deezer.searchSongs(
          cleanQuery,
          limit: 3,
        );
        if (dz.isNotEmpty) {
          return dz.first;
        }
      } catch (_) {}
    }
    try {
      final OnlineSearchPage page = await _jioSaavn.searchSongs(
        cleanQuery,
        limit: 5,
      );
      return page.items.isNotEmpty ? page.items.first : null;
    } catch (_) {
      return null;
    }
  }

  Duration get _alternateSearchTimeout =>
      providerTimeout <= const Duration(milliseconds: 2500)
      ? providerTimeout
      : const Duration(milliseconds: 2500);

  static int _providerSpeedRank(String providerId) {
    return switch (providerId.trim().toLowerCase()) {
      OnlineSourceProviders.directUrl => 0,
      OnlineSourceProviders.jiosaavn => 1,
      OnlineSourceProviders.newpipe => 2,
      OnlineSourceProviders.audius => 3,
      OnlineSourceProviders.ytMusic => 4,
      OnlineSourceProviders.youtube => 5,
      _ => 6,
    };
  }

  static bool _isDistinctiveTitle(String normalizedTitle) {
    final List<String> words = normalizedTitle
        .split(' ')
        .where((String w) => w.isNotEmpty)
        .toList(growable: false);
    if (words.isEmpty) return false;
    return words.length >= 2 || normalizedTitle.length >= 6;
  }

  Future<List<OnlineTrackResult>> _searchAllProvidersForAlternate(
    String query,
  ) async {
    final Duration timeout = _alternateSearchTimeout;
    final List<Future<List<OnlineTrackResult>>> searches =
        <Future<List<OnlineTrackResult>>>[];

    void search(
      String providerId,
      Future<List<OnlineTrackResult>> Function() fetch,
    ) {
      searches.add(() async {
        try {
          return await fetch().timeout(timeout);
        } catch (error) {
          developer.log(
            'Alternate search failed for $providerId (${error.runtimeType}).',
            name: 'Flute.playback',
          );
          return const <OnlineTrackResult>[];
        }
      }());
    }

    search(
      OnlineSourceProviders.jiosaavn,
      () async => (await _jioSaavn.searchSongs(query, limit: 15)).items,
    );
    search(
      OnlineSourceProviders.youtube,
      () async => (await _youTube.searchSongs(query, limit: 15)).items,
    );
    if (_audius != null) {
      search(
        OnlineSourceProviders.audius,
        () async => (await _audius.searchSongs(query, limit: 15)).items,
      );
    }
    if (_ytMusic != null) {
      search(
        OnlineSourceProviders.ytMusic,
        () async =>
            (await _ytMusic.searchSongs(query, songsOnlyFilter: true)).tracks,
      );
    }
    if (_newPipe != null) {
      for (final String service in <String>[
        'ytmusic_songs',
        'ytmusic_videos',
        'youtube',
        'soundcloud',
        'bandcamp',
      ]) {
        search(
          '${OnlineSourceProviders.newpipe}:$service',
          () => _newPipe.searchService(query, service: service, limit: 12),
        );
      }
    }
    // iTunes, Deezer and MusicBrainz are catalog-only in this app. Their
    // descriptors cannot be resolved without another, unverified search.
    final List<List<OnlineTrackResult>> results = await Future.wait(searches);
    return results
        .expand((List<OnlineTrackResult> items) => items)
        .toList(growable: false);
  }

  static bool _usesSameResolverEngine(String a, String b) {
    final String normA = a.trim().toLowerCase();
    final String normB = b.trim().toLowerCase();
    if (normA == normB) return true;
    const Set<String> explodeProviders = <String>{
      OnlineSourceProviders.youtube,
      OnlineSourceProviders.ytMusic,
    };
    return explodeProviders.contains(normA) && explodeProviders.contains(normB);
  }

  void _collectVerifiedAlternates({
    required OnlineTrackResult seed,
    required List<OnlineTrackResult> rawCandidates,
    required Duration durationTolerance,
    required Map<String, ({OnlineTrackResult track, TrackMatchEvaluation eval})>
    matches,
  }) {
    final int maxDiffMs = durationTolerance.inMilliseconds > 0
        ? durationTolerance.inMilliseconds
        : VerifiedTrackMatcher.tier2DurationToleranceMs;
    for (final OnlineTrackResult candidate in rawCandidates) {
      final bool sameEngine = _usesSameResolverEngine(
        candidate.providerId,
        seed.providerId,
      );
      final bool isExactSameItem =
          (sameEngine &&
              candidate.encryptedMediaUrl == seed.encryptedMediaUrl) ||
          (candidate.providerId == seed.providerId &&
              candidate.remoteId == seed.remoteId);
      if (isExactSameItem ||
          candidate.remoteId.trim().isEmpty ||
          candidate.encryptedMediaUrl.trim().isEmpty) {
        continue;
      }
      final TrackMatchEvaluation? eval = VerifiedTrackMatcher.evaluate(
        title: seed.title,
        artist: seed.artist,
        album: seed.album,
        durationMs: seed.durationMs,
        candidateTitle: candidate.title,
        candidateArtist: candidate.artist,
        candidateAlbum: candidate.album,
        candidateDurationMs: candidate.durationMs,
        tier2ToleranceMs: maxDiffMs,
      );
      if (eval == null) {
        continue;
      }
      final String key = candidate.encryptedMediaUrl;
      final existing = matches[key];
      if (existing == null ||
          eval.tier.index < existing.eval.tier.index ||
          (eval.tier == existing.eval.tier &&
              eval.score > existing.eval.score)) {
        matches[key] = (track: candidate, eval: eval);
      }
    }
  }

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 35),
  }) async {
    final String cleanTitle = VerifiedTrackMatcher.primaryTitle(seed.title);
    final String artist = VerifiedTrackMatcher.primaryArtist(seed.artist);
    final String albumOrMovie = VerifiedTrackMatcher.normalizeTitle(
      seed.album ?? '',
    );
    if (cleanTitle.isEmpty) {
      return const <OnlineTrackResult>[];
    }

    final String primaryQuery = artist.isNotEmpty
        ? '$cleanTitle $artist'
        : albumOrMovie.isNotEmpty
        ? '$cleanTitle $albumOrMovie'
        : cleanTitle;

    final Map<String, ({OnlineTrackResult track, TrackMatchEvaluation eval})>
    matches =
        <String, ({OnlineTrackResult track, TrackMatchEvaluation eval})>{};

    final List<OnlineTrackResult> primaryCandidates =
        await _searchAllProvidersForAlternate(primaryQuery);
    _collectVerifiedAlternates(
      seed: seed,
      rawCandidates: primaryCandidates,
      durationTolerance: durationTolerance,
      matches: matches,
    );

    if (matches.isEmpty) {
      final Set<String> fallbackQueries = <String>{
        if (artist.isNotEmpty) '$cleanTitle $artist official audio',
        if (albumOrMovie.isNotEmpty &&
            albumOrMovie != cleanTitle &&
            albumOrMovie != artist)
          '$cleanTitle $albumOrMovie',
        if (_isDistinctiveTitle(cleanTitle)) cleanTitle,
      }..remove(primaryQuery);

      if (fallbackQueries.isNotEmpty) {
        final List<List<OnlineTrackResult>> extraBatches = await Future.wait(
          fallbackQueries.map(_searchAllProvidersForAlternate),
        );
        for (final List<OnlineTrackResult> batch in extraBatches) {
          _collectVerifiedAlternates(
            seed: seed,
            rawCandidates: batch,
            durationTolerance: durationTolerance,
            matches: matches,
          );
        }
      }
    }

    final List<({OnlineTrackResult track, TrackMatchEvaluation eval})> ranked =
        matches.values.toList()..sort((a, b) {
          final int byTier = a.eval.tier.index.compareTo(b.eval.tier.index);
          if (byTier != 0) return byTier;
          final int byScore = b.eval.score.compareTo(a.eval.score);
          if (byScore != 0) return byScore;
          final int aCross = a.track.providerId != seed.providerId ? 0 : 1;
          final int bCross = b.track.providerId != seed.providerId ? 0 : 1;
          if (aCross != bCross) return aCross.compareTo(bCross);
          final int bySpeed = _providerSpeedRank(a.track.providerId)
              .compareTo(_providerSpeedRank(b.track.providerId));
          if (bySpeed != 0) return bySpeed;
          return a.track.remoteId.compareTo(b.track.remoteId);
        });
    return ranked.map((entry) => entry.track).toList(growable: false);
  }

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async {
    final String trimmed = rawUrl.trim();
    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !(parsed.scheme == 'http' || parsed.scheme == 'https') ||
        parsed.host.trim().isEmpty) {
      throw const OnlineMusicException(
        'Please paste a valid http/https YouTube or direct audio URL.',
        code: 'invalid_url',
      );
    }

    if (YouTubeOnlineMusicProvider.extractPlaylistId(parsed) != null) {
      return PastedPlaylistLink(await _youTube.importPlaylist(parsed));
    }

    if (YouTubeOnlineMusicProvider.extractVideoId(parsed) != null) {
      return PastedSingleTrackLink(await _youTube.resolveSingleVideo(parsed));
    }

    if (isDirectAudioUrl(parsed)) {
      return PastedSingleTrackLink(parseDirectAudioTrack(parsed));
    }

    throw const OnlineMusicException(
      'Unsupported link. Paste a YouTube video, YouTube playlist, or direct audio (.mp3/.m4a/.aac/.ogg) URL.',
      code: 'unsupported_link',
    );
  }

  Uri _parseValidatedUri(String rawUrl) {
    final Uri? uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.trim().isEmpty) {
      throw const OnlineMusicException(
        'Invalid direct audio stream URL.',
        code: 'invalid_direct_url',
      );
    }
    return uri;
  }

  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    final DateTime now = _nowProvider().toUtc();
    final ({List<OnlineTrackResult> items, DateTime expiresAt})? cached =
        _trendingCache;
    if (!forceRefresh && cached != null && now.isBefore(cached.expiresAt)) {
      return cached.items.take(limit).toList(growable: false);
    }

    final List<OnlineTrackResult> collected = <OnlineTrackResult>[];
    final List<Future<List<OnlineTrackResult>>> chartTasks =
        <Future<List<OnlineTrackResult>>>[
          if (_deezer != null)
            _deezer
                .fetchTrendingTracks(limit: limit)
                .timeout(providerTimeout)
                .catchError((Object _) => const <OnlineTrackResult>[]),
          if (_ytMusic != null)
            _ytMusic
                .fetchTrendingTracks(limit: limit)
                .timeout(providerTimeout)
                .catchError((Object _) => const <OnlineTrackResult>[]),
        ];

    if (chartTasks.isNotEmpty) {
      final List<List<OnlineTrackResult>> lists = await Future.wait(chartTasks);
      for (final List<OnlineTrackResult> part in lists) {
        collected.addAll(part);
      }
    }

    if (collected.isEmpty) {
      try {
        final OnlineSearchPage fallback = await _jioSaavn
            .searchSongs('Top Hits', limit: limit)
            .timeout(providerTimeout);
        collected.addAll(fallback.items);
      } catch (_) {}
    }

    final Map<String, OnlineTrackResult> deduped =
        <String, OnlineTrackResult>{};
    for (final OnlineTrackResult item in collected) {
      deduped.putIfAbsent(
        StrictQueryRelevanceFilter.dedupeKey(item),
        () => item,
      );
    }
    final List<OnlineTrackResult> frozen = List<OnlineTrackResult>.unmodifiable(
      deduped.values.take(limit),
    );
    if (frozen.isNotEmpty) {
      _trendingCache = (
        items: frozen,
        expiresAt: now.add(const Duration(minutes: 15)),
      );
    }
    return frozen;
  }

  @override
  Future<OnlineSuggestionBundle> fetchSuggestionBundle(String query) async {
    final String trimmed = query.trim();
    if (trimmed.length < 2) {
      return OnlineSuggestionBundle.empty;
    }

    final String key = trimmed.toLowerCase();
    final DateTime now = _nowProvider().toUtc();
    final ({OnlineSuggestionBundle bundle, DateTime expiresAt})? cached =
        _suggestCache[key];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        _suggestCache.remove(key);
        _suggestCache[key] = cached;
        return cached.bundle;
      }
      _suggestCache.remove(key);
    }

    OnlineSuggestionBundle? ytmBundle;
    final List<List<String>> lists = await Future.wait(<Future<List<String>>>[
      if (_ytMusic != null)
        () async {
          try {
            ytmBundle = await _withCancelableTimeout(
              _ytMusic.fetchSuggestions(trimmed),
            );
            return ytmBundle?.suggestions ?? const <String>[];
          } catch (_) {
            return const <String>[];
          }
        }(),
      _withCancelableTimeout(_jioSaavn.fetchAutocompleteSuggestions(trimmed))
          .catchError((Object _) => const <String>[]),
      if (_iTunes != null)
        _withCancelableTimeout(_iTunes.fetchAutocompleteSuggestions(trimmed))
            .catchError((Object _) => const <String>[]),
      _withCancelableTimeout(_youTube.fetchAutocompleteSuggestions(trimmed))
          .catchError((Object _) => const <String>[]),
    ]);

    final List<String> merged = <String>[];
    final Set<String> seen = <String>{};
    for (final List<String> list in lists) {
      for (final String suggestion in list) {
        final String clean = suggestion.trim();
        if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
          merged.add(clean);
          if (merged.length >= 8) {
            break;
          }
        }
      }
      if (merged.length >= 8) {
        break;
      }
    }
    final OnlineSuggestionBundle bundle = OnlineSuggestionBundle(
      suggestions: List<String>.unmodifiable(merged),
      correctedQuery: ytmBundle?.correctedQuery,
    );
    if (bundle.suggestions.isNotEmpty || bundle.correctedQuery != null) {
      _putSuggestCache(key, bundle, now.add(cacheTtl));
    }
    return bundle;
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async {
    final OnlineSuggestionBundle bundle = await fetchSuggestionBundle(query);
    return bundle.suggestions;
  }

  void _putSearchCache(String key, OnlineSearchPage page, DateTime expiresAt) {
    if (_searchCache.length >= _maxSearchCacheEntries) {
      _searchCache.remove(_searchCache.keys.first);
    }
    _searchCache[key] = (page: page, expiresAt: expiresAt);
  }

  void _putSuggestCache(
    String key,
    OnlineSuggestionBundle bundle,
    DateTime expiresAt,
  ) {
    if (_suggestCache.length >= _maxSuggestCacheEntries) {
      _suggestCache.remove(_suggestCache.keys.first);
    }
    _suggestCache[key] = (bundle: bundle, expiresAt: expiresAt);
  }

  @override
  void clearCache() {
    _searchCache.clear();
    _suggestCache.clear();
    _catalogBridgeCache.clear();
    _trendingCache = null;
    _iTunes?.clearCache();
    _audius?.clearCache();
    _jioSaavn.clearCache();
    _youTube.clearCache();
  }

  @override
  Future<List<OnlineTrackResult>> buildTasteRadioQueue(
    OnlineTrackResult seed, {
    TasteRadioMood mood = TasteRadioMood.moreLikeThis,
    int limit = 18,
    List<String> tasteArtists = const <String>[],
    List<String> preferredLanguages = const <String>[],
  }) async {
    final String primaryArtist = (seed.artist ?? '')
        .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
        .split(RegExp(r'[,&]'))
        .first
        .trim();
    final String cleanTitle = StrictQueryRelevanceFilter.cleanStudioTitle(
      seed.title,
    );

    final String detectedSeedLang = TrackLanguageDetector.detect(
      explicitLanguage: seed.language,
      title: cleanTitle,
      artist: seed.artist,
      album: seed.album,
    );
    final String language = detectedSeedLang.isNotEmpty
        ? detectedSeedLang
        : TrackLanguageDetector.normalizeLanguage(
            preferredLanguages.firstOrNull,
          );
    final String vibe = _vibeLabel(
      '$cleanTitle ${seed.artist ?? ''} ${seed.album ?? ''}',
      mood,
    );
    final List<String> matchingHistoryArtists = tasteArtists
        .where(
          (String artist) =>
              artist.trim().isNotEmpty &&
              artist.toLowerCase() != primaryArtist.toLowerCase() &&
              (language.isEmpty ||
                  !TrackLanguageDetector.hasConflictingLanguageCue(
                    expectedLanguage: language,
                    title: '',
                    artist: artist,
                  )),
        )
        .toList(growable: false);
    final List<String> defaultLangPeers = language.isNotEmpty
        ? TrackLanguageDetector.defaultPeerArtistsFor(language)
              .where(
                (String a) => a.toLowerCase() != primaryArtist.toLowerCase(),
              )
              .toList(growable: false)
        : const <String>[];
    final List<String> peerArtists =
        (matchingHistoryArtists.isNotEmpty
                ? matchingHistoryArtists
                : defaultLangPeers)
            .take(3)
            .toList(growable: false);
    final List<String> queries = <String>[
      if (language.isNotEmpty) '$vibe $language songs similar hits',
      if (language.isNotEmpty) '$language $vibe studio songs',
      for (final String artist in peerArtists) '$artist $language $vibe songs',
      if (primaryArtist.isNotEmpty) '$primaryArtist $language best songs',
      if (language.isNotEmpty) '$language hit songs',
      if (primaryArtist.isNotEmpty && language.isEmpty) '$primaryArtist songs',
    ].where((String q) => q.trim().isNotEmpty).toSet().toList(growable: false);

    final List<OnlineTrackResult> collected = <OnlineTrackResult>[];
    final List<Future<void>> tasks = <Future<void>>[];

    for (final String q in queries.take(5)) {
      tasks.add(() async {
        try {
          final OnlineSearchPage page = await _withCancelableTimeout(
            _jioSaavn.searchSongs(q, limit: 15),
          );
          collected.addAll(page.items);
        } catch (_) {}
      }());

      if (_ytMusic != null) {
        tasks.add(() async {
          try {
            final res = await _withCancelableTimeout(_ytMusic.searchSongs(q));
            collected.addAll(res.tracks);
          } catch (_) {}
        }());
      }

      if (_deezer != null) {
        tasks.add(() async {
          try {
            final List<OnlineTrackResult> dz = await _withCancelableTimeout(
              _deezer.searchSongs(q, limit: 12),
            );
            collected.addAll(dz);
          } catch (_) {}
        }());
      }

      if (_newPipe != null) {
        tasks.add(() async {
          try {
            final OnlineSearchPage np = await _withCancelableTimeout(
              _newPipe.searchSongs(q, limit: 10),
            );
            collected.addAll(np.items);
          } catch (_) {}
        }());
      }
    }

    await Future.wait(tasks);
    final List<OnlineTrackResult> filtered =
        StrictQueryRelevanceFilter.filterTasteRadioCandidates(seed, collected);
    final List<OnlineTrackResult> languagePool = <OnlineTrackResult>[];
    if (language.isNotEmpty) {
      final List<OnlineTrackResult> confirmedSame = <OnlineTrackResult>[];
      final List<OnlineTrackResult> neutralFallback = <OnlineTrackResult>[];
      final String normSeedArtist = _primaryArtist(primaryArtist);
      for (final OnlineTrackResult cand in filtered) {
        final String candLang = TrackLanguageDetector.detect(
          explicitLanguage: cand.language,
          title: cand.title,
          artist: cand.artist,
          album: cand.album,
        );
        if (candLang == language) {
          confirmedSame.add(cand);
        } else if (candLang.isEmpty &&
            !TrackLanguageDetector.hasConflictingLanguageCue(
              expectedLanguage: language,
              title: cand.title,
              artist: cand.artist,
              album: cand.album,
            )) {
          final String candArtist = _primaryArtist(cand.artist ?? '');
          if (TrackLanguageDetector.isStrongArtistMatch(
                cand.artist ?? '',
                language,
              ) ||
              (normSeedArtist.isNotEmpty && candArtist == normSeedArtist) ||
              language == 'English') {
            neutralFallback.add(cand);
          }
        }
      }
      languagePool.addAll(confirmedSame);
      if (languagePool.length < limit) {
        languagePool.addAll(neutralFallback);
      }
    } else {
      languagePool.addAll(filtered);
    }

    final String seedArtist = _primaryArtist(primaryArtist);
    final Map<String, int> artistCounts = <String, int>{};
    final List<OnlineTrackResult> diverse = <OnlineTrackResult>[];
    for (final OnlineTrackResult candidate in languagePool) {
      final String artist = _primaryArtist(candidate.artist ?? '');
      final int count = artistCounts[artist] ?? 0;
      if (artist.isNotEmpty && artist == seedArtist && count >= 2) continue;
      if (artist.isNotEmpty && artist != seedArtist && count >= 2) continue;
      if (diverse.length < 2 &&
          artist.isNotEmpty &&
          diverse.isNotEmpty &&
          _primaryArtist(diverse.last.artist ?? '') == artist) {
        continue;
      }
      if (artist.isNotEmpty) artistCounts[artist] = count + 1;
      diverse.add(candidate);
      if (diverse.length >= limit) break;
    }
    return List<OnlineTrackResult>.unmodifiable(diverse);
  }

  String _primaryArtist(String filteredArtist) => filteredArtist
      .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
      .split(RegExp(r'[, &]'))
      .first
      .trim()
      .toLowerCase();

  String _vibeLabel(String text, TasteRadioMood mood) {
    final String value = text.toLowerCase();
    if (RegExp(r'chill|acoustic|rain|night|lo.?fi').hasMatch(value) ||
        mood == TasteRadioMood.chillSwitch) {
      return 'chill mellow';
    }
    if (RegExp(r'party|dance|celebration|club').hasMatch(value)) {
      return 'upbeat party';
    }
    if (RegExp(r'romantic|love|melody|soul').hasMatch(value)) {
      return 'romantic soulful';
    }
    if (RegExp(r'mass|power|energy|workout').hasMatch(value)) {
      return 'mass energetic';
    }
    if (RegExp(r'classic|retro|evergreen|old').hasMatch(value)) {
      return 'classic';
    }
    if (RegExp(r'instrumental|bgm|score|theme').hasMatch(value)) {
      return 'instrumental film score';
    }
    return 'popular studio';
  }

  /// Closes underlying HTTP resources cleanly.
  void close() {
    _isClosed = true;
    for (final Timer timer in _activeTimers.toList(growable: false)) {
      timer.cancel();
    }
    _activeTimers.clear();
    clearCache();
  }
}
