import '../stream_links/stream_link_models.dart';
import 'online_music_models.dart';
import 'strict_query_relevance_filter.dart';

/// Provider-agnostic contract for multi-source online catalog search, relevance
/// filtering, live autocomplete suggestions, pasted-link resolution, and
/// on-demand streaming without caching audio bytes locally.
abstract interface class OnlineMusicProvider {
  /// Stable identifier for this online catalog (e.g. `'jiosaavn'`, `'youtube'`,
  /// or `'aggregated'`).
  String get providerId;

  /// Searches full-length songs matching [query] at 1-based [page], optionally
  /// scoped by [sourceFilter].
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  });

  /// Returns live query/song title autocomplete suggestions for [query].
  Future<List<String>> fetchAutocompleteSuggestions(String query);

  /// Resolves ordered candidate HTTPS stream [Uri] values from [encryptedMediaUrl]
  /// starting at the user's [quality] preference and stepping down bitrates.
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  });

  /// Resolves a playable primary HTTPS stream [Uri] from [encryptedMediaUrl]
  /// tuned to [quality].
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  });

  /// Resolves a complete [ResolvedAudioStream] (supporting both direct URIs and
  /// in-memory chunked `byteStreamFactory` descriptors) at step [retryStep].
  ///
  /// Throws [OnlineMusicException] with code `'online_fallbacks_exhausted'`
  /// when no lower-bitrate candidates remain for [retryStep].
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  });

  /// Searches alternate providers for working streams closely matching [seed]'s
  /// title, artist, and duration (within [durationTolerance]).
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  });

  /// Resolves a pasted YouTube video link, YouTube playlist URL, or direct
  /// HTTPS audio URL (`.mp3`, `.m4a`, `.aac`, `.ogg`, etc.).
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl);

  /// Clears any RAM-only search or stream URL caches.
  void clearCache();
}

/// Optional interface for multi-source providers supporting progressive
/// first-byte result streaming as fastest providers respond first.
abstract interface class ProgressiveOnlineMusicProvider
    implements OnlineMusicProvider {
  /// Streams incremental [OnlineSearchPage] updates starting as soon as the
  /// fastest catalog responds, finalizing with `isPartial == false`.
  Stream<OnlineSearchPage> searchSongsProgressive(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  });
}

/// Optional interface for multi-source providers capable of building a
/// deduplicated taste-based radio queue seeded by a track and mood.
abstract interface class RadioCapableOnlineMusicProvider {
  /// Builds an upcoming taste-based radio queue matched to [seed] and [mood],
  /// excluding duplicate titles/remixes/covers of [seed].
  Future<List<OnlineTrackResult>> buildTasteRadioQueue(
    OnlineTrackResult seed, {
    TasteRadioMood mood = TasteRadioMood.moreLikeThis,
    int limit = 18,
    List<String> tasteArtists = const <String>[],
    List<String> preferredLanguages = const <String>[],
  });
}

/// Optional track-aware stream resolution used by multi-source providers to
/// race matching catalogs with the saved source instead of locking playback to
/// one provider identifier.
abstract interface class TrackAwareOnlineStreamProvider {
  Future<ResolvedAudioStream> resolvePlayableTrack(
    OnlineTrackResult seed,
    AudioQualityMode quality, {
    int retryStep = 0,
    bool forceRefresh = false,
  });
}

/// Optional extended discovery interface providing Trending charts and spell-fix
/// suggestion bundles.
abstract interface class DiscoverableOnlineMusicProvider {
  /// Fetches live autocomplete predictions paired with an optional `"Did you mean"` fix.
  Future<OnlineSuggestionBundle> fetchSuggestionBundle(String query);

  /// Fetches curated trending chart hits for empty-Search discovery.
  Future<List<OnlineTrackResult>> fetchTrendingTracks({
    int limit = 20,
    bool forceRefresh = false,
  });
}

/// Uniform progressive search helper working for both
/// [ProgressiveOnlineMusicProvider] and single-shot [OnlineMusicProvider]
/// implementations.
extension ProgressiveOnlineSearchExtension on OnlineMusicProvider {
  /// Streams [OnlineSearchPage] incrementally when supported, or wraps
  /// single-shot [searchSongs] cleanly.
  Stream<OnlineSearchPage> searchSongsProgressive(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) {
    final OnlineMusicProvider self = this;
    if (self is ProgressiveOnlineMusicProvider) {
      return self.searchSongsProgressive(
        query,
        page: page,
        limit: limit,
        sourceFilter: sourceFilter,
      );
    }
    return Stream<OnlineSearchPage>.fromFuture(
      searchSongs(query, page: page, limit: limit, sourceFilter: sourceFilter),
    );
  }

  /// Fetches live autocomplete predictions paired with an optional spell fix.
  Future<OnlineSuggestionBundle> fetchSuggestionBundle(String query) async {
    final OnlineMusicProvider self = this;
    if (self is DiscoverableOnlineMusicProvider) {
      return (self as DiscoverableOnlineMusicProvider).fetchSuggestionBundle(
        query,
      );
    }
    final List<String> suggestions = await fetchAutocompleteSuggestions(query);
    return OnlineSuggestionBundle(suggestions: suggestions);
  }

  /// Fetches Trending chart tracks for empty Search, returning empty when unsupported.
  Future<List<OnlineTrackResult>> fetchTrendingTracks({
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    final OnlineMusicProvider self = this;
    if (self is DiscoverableOnlineMusicProvider) {
      return (self as DiscoverableOnlineMusicProvider).fetchTrendingTracks(
        limit: limit,
        forceRefresh: forceRefresh,
      );
    }
    return const <OnlineTrackResult>[];
  }

  /// Builds a deduplicated taste-based radio queue seeded by [seed] and [mood].
  Future<List<OnlineTrackResult>> buildTasteRadioQueue(
    OnlineTrackResult seed, {
    TasteRadioMood mood = TasteRadioMood.moreLikeThis,
    int limit = 18,
    List<String> tasteArtists = const <String>[],
    List<String> preferredLanguages = const <String>[],
  }) async {
    final OnlineMusicProvider self = this;
    if (self is RadioCapableOnlineMusicProvider) {
      return (self as RadioCapableOnlineMusicProvider).buildTasteRadioQueue(
        seed,
        mood: mood,
        limit: limit,
        tasteArtists: tasteArtists,
        preferredLanguages: preferredLanguages,
      );
    }
    final String artist = (seed.artist ?? '').split(',').first.trim();
    final String query = switch (mood) {
      TasteRadioMood.sameArtist =>
        artist.isNotEmpty ? '$artist hits' : seed.title,
      TasteRadioMood.chillSwitch =>
        artist.isNotEmpty ? '$artist acoustic chill' : 'chill acoustic melody',
      TasteRadioMood.moreLikeThis =>
        artist.isNotEmpty
            ? (seed.album?.trim().isNotEmpty == true
                  ? '$artist ${seed.album}'
                  : '$artist songs')
            : seed.title,
    };
    try {
      final OnlineSearchPage page = await searchSongs(query, limit: limit + 6);
      return StrictQueryRelevanceFilter.filterTasteRadioCandidates(
        seed,
        page.items,
      ).take(limit).toList(growable: false);
    } catch (_) {
      return const <OnlineTrackResult>[];
    }
  }
}
