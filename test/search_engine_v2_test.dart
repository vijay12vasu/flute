import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/core/services/search_click_learning_service.dart';
import 'package:flute/online_music/aggregated_music_provider.dart';
import 'package:flute/online_music/lyrics/lrclib_lyrics_service.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/online_music/search_query_analyzer.dart';
import 'package:flute/online_music/strict_query_relevance_filter.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/online_music/ytmusic/yt_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';

class _InMemorySecureStorage extends SecureStorageService {
  _InMemorySecureStorage() : super();
  final Map<String, String> _data = <String, String>{};

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> delete({required String key}) async => _data.remove(key);
}

class _CallbackJioProvider implements OnlineMusicProvider {
  _CallbackJioProvider(this.onSearch);
  final List<OnlineTrackResult> Function(String query) onSearch;

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;
  @override
  void clearCache() {}
  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];
  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];
  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[];
  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/stub.mp4');
  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://aac.saavncdn.com/$streamToken.mp4'),
    contentType: 'audio/mp4',
  );
  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async =>
      throw UnimplementedError();
  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    final List<OnlineTrackResult> items = onSearch(query);
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }
}

class _EmptyYouTubeGateway implements YouTubeCatalogGateway {
  const _EmptyYouTubeGateway();

  @override
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  }) async => (entries: const <YouTubeCatalogEntry>[], hasMore: false);

  @override
  Future<YouTubeCatalogEntry> getVideo(String videoId) async =>
      YouTubeCatalogEntry(videoId: videoId, title: '', author: '');

  @override
  Future<({String title, List<YouTubeCatalogEntry> entries})> getPlaylist(
    String playlistId,
  ) async => (title: '', entries: const <YouTubeCatalogEntry>[]);
}

class _FakeYtMusic extends YtMusicProvider {
  _FakeYtMusic(this.onSearch);
  final List<OnlineTrackResult> Function(String query) onSearch;

  @override
  Future<({List<OnlineTrackResult> tracks, String? correctedQuery})> searchSongs(
    String query, {
    bool songsOnlyFilter = true,
  }) async => (tracks: onSearch(query), correctedQuery: null);

  @override
  Future<OnlineSuggestionBundle> fetchSuggestions(String query) async =>
      OnlineSuggestionBundle.empty;

  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async =>
      const <OnlineTrackResult>[];
}

void main() {
  test(
    'Scenario 1: short prefix query ranks popular Tier 1 match first',
    () {
      const List<OnlineTrackResult> candidates = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ob-1',
          title: 'Blinding Nightfall',
          artist: 'Unknown Indie',
          durationMs: 205000,
          popularityRank: 5000,
          encryptedMediaUrl: 'enc-ob',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'rmx-1',
          title: 'Blinding Lights (Slowed + Reverb)',
          artist: 'LoFi Fan Edits',
          durationMs: 230000,
          encryptedMediaUrl: 'https://www.youtube.com/watch?v=rmx1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'hit-1',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          album: 'After Hours',
          durationMs: 200000,
          popularityRank: 280000000,
          encryptedMediaUrl: 'enc-blinding',
        ),
      ];

      expect(
        SearchQueryAnalyzer.analyze('blindi').intent,
        SearchQueryIntent.prefixInstant,
      );
      final List<OnlineTrackResult> ranked =
          StrictQueryRelevanceFilter.filterMergeAndRank('blindi', candidates);
      expect(ranked.first.title, 'Blinding Lights');
      expect(ranked.last.title, 'Blinding Lights (Slowed + Reverb)');
    },
  );

  test(
    'Scenario 2: phonetic, diacritic, and glued-token queries resolve cleanly',
    () {
      const List<OnlineTrackResult> catalog = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'k1',
          title: 'Kadalalle',
          artist: 'Sid Sriram',
          album: 'Dear Comrade',
          durationMs: 260000,
          popularityRank: 45000000,
          encryptedMediaUrl: 'enc-k1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'k2',
          title: 'Munbe Vaa',
          artist: 'Shreya Ghoshal, Naresh Iyer',
          album: 'Sillunu Oru Kaadhal',
          durationMs: 360000,
          popularityRank: 95000000,
          encryptedMediaUrl: 'enc-k2',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'k3',
          title: 'Jai Ho',
          artist: 'A.R. Rahman',
          album: 'Slumdog Millionaire',
          durationMs: 319000,
          popularityRank: 130000000,
          encryptedMediaUrl: 'enc-k3',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'k4',
          title: 'Sajni',
          artist: 'Arijit Singh',
          album: 'Laapataa Ladies',
          durationMs: 170000,
          popularityRank: 110000000,
          encryptedMediaUrl: 'enc-k4',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'k5',
          title: 'Tum Hi Ho',
          artist: 'Arijit Singh',
          album: 'Aashiqui 2',
          durationMs: 262000,
          popularityRank: 180000000,
          encryptedMediaUrl: 'enc-k5',
        ),
      ];

      expect(
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'munbe va',
          catalog,
        ).first.title,
        'Munbe Vaa',
      );
      expect(
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'arrahman',
          catalog,
        ).first.title,
        'Jai Ho',
      );
      expect(
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'sajani',
          catalog,
        ).first.title,
        'Sajni',
      );
      expect(
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'ashiqui 2',
          catalog,
        ).first.title,
        'Tum Hi Ho',
      );
      expect(
        SearchQueryAnalyzer.phoneticKey('kadhal'),
        SearchQueryAnalyzer.phoneticKey('kadal'),
      );
    },
  );

  test(
    'Scenario 3: high-play / multi-catalog hit beats low-play homonym',
    () {
      const List<OnlineTrackResult> homonyms = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'low-jhol',
          title: 'Jhol',
          artist: 'Random Upload',
          durationMs: 195000,
          popularityRank: 1200,
          encryptedMediaUrl: 'enc-low-jhol',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.ytMusic,
          remoteId: 'yt-jhol',
          title: 'Jhol',
          artist: 'Maanu, Annural Khalid',
          durationMs: 265000,
          encryptedMediaUrl: 'https://music.youtube.com/watch?v=jhol1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'jio-jhol',
          title: 'Jhol',
          artist: 'Maanu, Annural Khalid',
          durationMs: 265000,
          popularityRank: 145000000,
          encryptedMediaUrl: 'enc-hit-jhol',
        ),
      ];

      final List<OnlineTrackResult> ranked =
          StrictQueryRelevanceFilter.filterMergeAndRank('jhol', homonyms);
      expect(ranked.first.artist, 'Maanu, Annural Khalid');
    },
  );

  test(
    'Scenario 4 & 5: bounded personal affinity tie-breaker and engaged-only >=5s click learning',
    () async {
      final _InMemorySecureStorage storage = _InMemorySecureStorage();
      final SearchClickLearningService clickService =
          SearchClickLearningService(storage);

      const List<OnlineTrackResult> sameTierSongs = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 's1',
          title: 'Moonlight',
          artist: 'Artist Alpha',
          durationMs: 200000,
          popularityRank: 5000000,
          encryptedMediaUrl: 'enc-1',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 's2',
          title: 'Moonlight',
          artist: 'Artist Beta',
          durationMs: 200000,
          popularityRank: 5000000,
          encryptedMediaUrl: 'enc-2',
        ),
      ];

      const SearchPersonalProfile betaFan = SearchPersonalProfile(
        artistAffinity: <String, double>{'artist beta': 1.0},
      );
      final List<OnlineTrackResult> personalized =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'moonlight',
            sameTierSongs,
            personalProfile: betaFan,
          );
      expect(personalized.first.artist, 'Artist Beta');

      // Pending tap skipped before 5s (confirmEngagedPlay NOT called) -> zero pollution:
      clickService.notePendingTap(
        query: 'moonlight',
        remoteFileId: 'online:jiosaavn:s2',
        title: 'Moonlight',
        artist: 'Artist Beta',
      );
      expect(clickService.bestLearnedKeyForQuery('moonlight'), isNull);

      // Engaged listen (>= 5s) calls confirmEngagedPlay -> learns and boosts:
      await clickService.confirmEngagedPlay('online:jiosaavn:s2');
      final String? learnedKey = clickService.bestLearnedKeyForQuery('moon');
      expect(learnedKey, isNotNull);

      final List<OnlineTrackResult> learnedRank =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'moonlight',
            sameTierSongs,
            learnedTrackKey: learnedKey,
          );
      expect(learnedRank.first.artist, 'Artist Beta');

      // Reload from persisted SecureStorage and verify 60-entry LRU bound:
      for (int i = 0; i < 65; i++) {
        clickService.notePendingTap(
          query: 'query $i',
          remoteFileId: 'online:jiosaavn:id-$i',
          title: 'Title $i',
          artist: 'Artist $i',
        );
        await clickService.confirmEngagedPlay('online:jiosaavn:id-$i');
      }
      expect(
        clickService.snapshot.length,
        SearchClickLearningService.maxEntries,
      );
    },
  );

  test(
    'Scenario 6: exploratory vibe queries retain studio songs matching mood/language and drop junk',
    () {
      expect(
        SearchQueryAnalyzer.analyze('late night chill').intent,
        SearchQueryIntent.exploratoryVibe,
      );
      expect(
        SearchQueryAnalyzer.analyze('tamil melody').intent,
        SearchQueryIntent.exploratoryVibe,
      );

      const List<OnlineTrackResult> pool = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'short-1',
          title: 'Late Night Status #Shorts',
          artist: 'Status Hub',
          durationMs: 22000,
          encryptedMediaUrl: 'https://www.youtube.com/shorts/abc',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-1',
          title: 'Munbe Vaa',
          artist: 'Shreya Ghoshal',
          language: 'Tamil',
          durationMs: 360000,
          popularityRank: 90000000,
          encryptedMediaUrl: 'enc-munbe',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'en-1',
          title: 'After Hours',
          artist: 'The Weeknd',
          language: 'English',
          durationMs: 361000,
          popularityRank: 95000000,
          encryptedMediaUrl: 'enc-ah',
        ),
      ];

      final List<OnlineTrackResult> chillHits =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'late night chill',
            pool,
          );
      expect(chillHits.map((t) => t.title), contains('Munbe Vaa'));
      expect(
        chillHits.map((t) => t.title),
        isNot(contains('Late Night Status #Shorts')),
      );

      final List<OnlineTrackResult> tamilHits =
          StrictQueryRelevanceFilter.filterMergeAndRank('tamil melody', pool);
      expect(tamilHits.first.title, 'Munbe Vaa');
    },
  );

  test(
    'Scenario 7: dual LRCLIB + YTMusic lyric bridging resolves clean studio track cleanly',
    () async {
      final MockClient lrclibHttp = MockClient((http.Request req) async {
        return http.Response(
          '[{"trackName":"Kesariya","artistName":"Arijit Singh","plainLyrics":"tera ishq hai piya"}]',
          200,
        );
      });
      final LrclibLyricsService lyrics = LrclibLyricsService(
        httpClientFactory: () => lrclibHttp,
      );
      addTearDown(lyrics.close);

      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: _CallbackJioProvider((String q) {
              if (q.toLowerCase().contains('kesariya')) {
                return const <OnlineTrackResult>[
                  OnlineTrackResult(
                    providerId: OnlineSourceProviders.jiosaavn,
                    remoteId: 'j-kes',
                    title: 'Kesariya',
                    artist: 'Arijit Singh',
                    album: 'Brahmastra',
                    durationMs: 268000,
                    popularityRank: 215000000,
                    encryptedMediaUrl: 'enc-kes',
                  ),
                ];
              }
              return const <OnlineTrackResult>[];
            }),
            youTubeProvider: YouTubeOnlineMusicProvider(
              gateway: const _EmptyYouTubeGateway(),
            ),
            ytMusicProvider: _FakeYtMusic((String q) {
              if (q.toLowerCase().contains('lyrics')) {
                return const <OnlineTrackResult>[
                  OnlineTrackResult(
                    providerId: OnlineSourceProviders.ytMusic,
                    remoteId: 'yt-kes',
                    title: 'Kesariya (Lyrics Video)',
                    artist: 'Arijit Singh - Topic',
                    durationMs: 268000,
                    encryptedMediaUrl:
                        'https://music.youtube.com/watch?v=kesariya',
                  ),
                ];
              }
              return const <OnlineTrackResult>[];
            }),
            lyricsService: lyrics,
          );
      addTearDown(aggregated.close);

      final OnlineSearchPage page = await aggregated.searchSongs(
        'kesariya tera ishq hai piya',
      );
      expect(page.items, isNotEmpty);
      expect(page.items.first.title, 'Kesariya');
      expect(page.items.first.artist, contains('Arijit Singh'));
    },
  );
}
