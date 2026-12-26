import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flute/online_music/aggregated_music_provider.dart';
import 'package:flute/online_music/deezer/deezer_music_provider.dart';
import 'package:flute/online_music/lyrics/lrclib_lyrics_service.dart';
import 'package:flute/online_music/newpipe/newpipe_music_provider.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/online_music/strict_query_relevance_filter.dart';
import 'package:flute/online_music/verified_track_matcher.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/online_music/ytmusic/yt_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/youtube/youtube_stream_resolver.dart';

class _FakeJioSaavn implements OnlineMusicProvider {
  List<OnlineTrackResult> searchResponse = const <OnlineTrackResult>[];
  bool shouldThrow = false;
  Future<void>? searchGate;

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  void clearCache() {}

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => searchResponse;

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[
    Uri.parse('https://aac.saavncdn.com/${encryptedMediaUrl}_96.mp4'),
  ];

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://aac.saavncdn.com/${encryptedMediaUrl}_96.mp4');

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://aac.saavncdn.com/${streamToken}_96.mp4'),
    contentType: 'audio/mp4',
  );

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    await searchGate;
    if (shouldThrow) {
      throw const OnlineMusicException('JioSaavn temporarily down');
    }
    return OnlineSearchPage(
      items: searchResponse,
      page: page,
      hasMore: false,
      total: searchResponse.length,
    );
  }
}

class _FakeYouTubeCatalogGateway implements YouTubeCatalogGateway {
  List<YouTubeCatalogEntry> searchEntries = const <YouTubeCatalogEntry>[];
  ({String title, List<YouTubeCatalogEntry> entries}) playlistResult = (
    title: 'Roadtrip Acoustic Mix',
    entries: const <YouTubeCatalogEntry>[],
  );
  YouTubeCatalogEntry singleVideo = const YouTubeCatalogEntry(
    videoId: 'ytSingle01',
    title: 'Night Drive',
    author: 'Indie Band - Topic',
    duration: Duration(minutes: 3, seconds: 40),
  );

  @override
  Future<({String title, List<YouTubeCatalogEntry> entries})> getPlaylist(
    String playlistId,
  ) async => playlistResult;

  @override
  Future<YouTubeCatalogEntry> getVideo(String videoId) async => singleVideo;

  @override
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  }) async => (entries: searchEntries, hasMore: false);
}

class _StubYouTubeGateway implements YouTubeClientGateway {
  final List<AudioQualityMode> requestedQualities = <AudioQualityMode>[];

  @override
  Future<List<YouTubeAudioCandidate>> getAudioOnlyStreams(
    String videoId, {
    YouTubeClientProfile clientProfile = YouTubeClientProfile.androidVr,
  }) async {
    return <YouTubeAudioCandidate>[
      YouTubeAudioCandidate(
        url: Uri.parse(
          'https://rr1---sn.googlevideo.com/videoplayback?id=$videoId&itag=140',
        ),
        bitrateBitsPerSecond: 128000,
        containerName: 'mp4',
        mimeType: 'audio/mp4',
        codec: 'mp4a.40.2',
        contentLength: 3000000,
        clientProfile: clientProfile,
      ),
    ];
  }

  @override
  Future<({String title, Duration? duration, bool isLive})> getVideoInfo(
    String videoId,
  ) async => (
    title: 'Stub Video',
    duration: const Duration(minutes: 3),
    isLive: false,
  );
}

void main() {
  test('YouTubeOnlineMusicProvider filters Shorts (<30s), live streams, and >20m videos, cleans Topic suffix, imports playlists, and steps quality', () async {
    final _FakeYouTubeCatalogGateway catalog = _FakeYouTubeCatalogGateway();
    catalog.searchEntries = const <YouTubeCatalogEntry>[
      YouTubeCatalogEntry(
        videoId: 'short1',
        title: 'Kesariya Short Clip',
        author: 'Clipper',
        duration: Duration(seconds: 18),
      ),
      YouTubeCatalogEntry(
        videoId: 'live1',
        title: 'Kesariya 24/7 Live Radio',
        author: 'Radio',
        duration: Duration(minutes: 4),
        isLive: true,
      ),
      YouTubeCatalogEntry(
        videoId: 'long1',
        title: 'Kesariya 1 Hour LoFi Mashup',
        author: 'LongChannel',
        duration: Duration(minutes: 45),
      ),
      YouTubeCatalogEntry(
        videoId: 'realVideo01',
        title: 'Kesariya',
        author: 'Arijit Singh - Topic',
        duration: Duration(minutes: 4, seconds: 28),
      ),
    ];

    final YouTubeStreamResolver streamResolver = YouTubeStreamResolver(
      gateway: _StubYouTubeGateway(),
      streamProbe: (_, _) async => const YouTubeProbeResult(
        statusCode: 206,
        bytesRead: 512,
        totalLength: 3000000,
      ),
    );
    final YouTubeOnlineMusicProvider yt = YouTubeOnlineMusicProvider(
      gateway: catalog,
      streamResolver: streamResolver,
    );

    final OnlineSearchPage searchPage = await yt.searchSongs('Kesariya');
    expect(searchPage.items, hasLength(1));
    expect(searchPage.items.single.remoteId, 'realVideo01');
    expect(searchPage.items.single.artist, 'Arijit Singh');
    expect(searchPage.items.single.providerId, OnlineSourceProviders.youtube);

    // Playlist import skips live/short and imports music entries
    catalog.playlistResult = (
      title: 'Chill Hindi Acoustic',
      entries: const <YouTubeCatalogEntry>[
        YouTubeCatalogEntry(
          videoId: 'pl1',
          title: 'Song One',
          author: 'Artist One - Topic',
          duration: Duration(minutes: 3, seconds: 20),
        ),
        YouTubeCatalogEntry(
          videoId: 'plShort',
          title: 'Intro Bumper',
          author: 'Bumper',
          duration: Duration(seconds: 5),
        ),
      ],
    );
    final OnlinePlaylistImportResult imported = await yt.importPlaylist(
      Uri.parse('https://www.youtube.com/playlist?list=PL123456'),
    );
    expect(imported.playlistTitle, 'Chill Hindi Acoustic');
    expect(imported.tracks.single.remoteId, 'pl1');
    expect(imported.tracks.single.artist, 'Artist One');

    // Step-down quality ladder reaches balanced then throws exhausted on high+3
    final ResolvedAudioStream step0 = await yt.resolvePlayableStream(
      'https://www.youtube.com/watch?v=realVideo01',
      AudioQualityMode.balanced,
      retryStep: 0,
    );
    expect(step0.byteStreamFactory, isNotNull);
    await expectLater(
      () => yt.resolvePlayableStream(
        'https://www.youtube.com/watch?v=realVideo01',
        AudioQualityMode.balanced,
        retryStep: 2,
      ),
      throwsA(
        isA<OnlineMusicException>().having(
          (OnlineMusicException e) => e.code,
          'code',
          'online_fallbacks_exhausted',
        ),
      ),
    );
  });

  test(
    'alternate lookup keeps healthy providers when another times out',
    () async {
      final _FakeJioSaavn jio = _FakeJioSaavn()
        ..searchGate = Completer<void>().future;
      final _FakeYouTubeCatalogGateway gateway = _FakeYouTubeCatalogGateway()
        ..searchEntries = const <YouTubeCatalogEntry>[
          YouTubeCatalogEntry(
            videoId: 'exact',
            title: 'Aurora Nights (Official Video)',
            author: 'Synth Duo - Topic',
            duration: Duration(seconds: 180),
          ),
          YouTubeCatalogEntry(
            videoId: 'cover',
            title: 'Aurora Nights (Cover)',
            author: 'Synth Duo',
            duration: Duration(seconds: 180),
          ),
        ];
      final AggregatedOnlineMusicProvider provider =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: jio,
            youTubeProvider: YouTubeOnlineMusicProvider(
              gateway: gateway,
              streamResolver: YouTubeStreamResolver(
                gateway: _StubYouTubeGateway(),
              ),
            ),
            providerTimeout: const Duration(milliseconds: 40),
          );
      final List<OnlineTrackResult> matches = await provider
          .findAlternateSources(
            const OnlineTrackResult(
              providerId: OnlineSourceProviders.audius,
              remoteId: 'original',
              title: 'Aurora Nights',
              artist: 'Synth Duo',
              durationMs: 180000,
              encryptedMediaUrl: 'original',
            ),
          );
      expect(matches.map((track) => track.remoteId), <String>['exact']);
      provider.clearCache();
    },
  );

  test('AggregatedOnlineMusicProvider merges parallel results, prefers JioSaavn on duplicates, drops junk via strict relevance, handles pasted links, and finds ±15s cross-provider fallbacks', () async {
    final _FakeJioSaavn jio = _FakeJioSaavn();
    final _FakeYouTubeCatalogGateway ytCatalog = _FakeYouTubeCatalogGateway();
    final YouTubeOnlineMusicProvider yt = YouTubeOnlineMusicProvider(
      gateway: ytCatalog,
      streamResolver: YouTubeStreamResolver(
        gateway: _StubYouTubeGateway(),
        streamProbe: (_, _) async =>
            const YouTubeProbeResult(statusCode: 206, bytesRead: 512),
      ),
    );
    final AggregatedOnlineMusicProvider aggregated =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: jio,
          youTubeProvider: yt,
        );

    jio.searchResponse = const <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'jio-kesariya',
        title: 'Kesariya',
        artist: 'Arijit Singh',
        album: 'Brahmastra',
        durationMs: 268000,
        encryptedMediaUrl: 'enc-kesariya',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'jio-junk',
        title: 'Random Unrelated Trending Mix',
        artist: 'DJ Nobody',
        durationMs: 180000,
        encryptedMediaUrl: 'enc-junk',
      ),
    ];

    ytCatalog.searchEntries = const <YouTubeCatalogEntry>[
      YouTubeCatalogEntry(
        videoId: 'yt-kesariya',
        title: 'Kesariya (Official Video)',
        author: 'Arijit Singh',
        duration: Duration(minutes: 4, seconds: 28),
      ),
      YouTubeCatalogEntry(
        videoId: 'yt-kesariya-unplugged',
        title: 'Kesariya Unplugged Acoustic',
        author: 'Nikhita Acoustic',
        duration: Duration(minutes: 3, seconds: 50),
      ),
    ];

    // 1. All filter merges & dedupes near-identical title+artist preferring JioSaavn
    final OnlineSearchPage allPage = await aggregated.searchSongs(
      'Kesariya',
      sourceFilter: OnlineSearchSourceFilter.all,
    );
    expect(allPage.items.map((OnlineTrackResult r) => r.remoteId), <String>[
      'jio-kesariya',
      'yt-kesariya-unplugged',
    ]);

    // 2. Unrelated gibberish query drops unrelated filler -> empty page!
    final OnlineSearchPage junkPage = await aggregated.searchSongs(
      'Xyzzy Qwerty Flubber',
      sourceFilter: OnlineSearchSourceFilter.all,
    );
    expect(junkPage.items, isEmpty);
    expect(junkPage.total, 0);

    // 3. Direct HTTPS audio URL resolution
    final PastedLinkResolution direct = await aggregated.resolvePastedLink(
      'https://cdn.example.com/audio/01%20-%20Aurora%20Breeze.mp3',
    );
    expect(direct, isA<PastedSingleTrackLink>());
    final OnlineTrackResult directTrack =
        (direct as PastedSingleTrackLink).track;
    expect(directTrack.providerId, OnlineSourceProviders.directUrl);
    expect(directTrack.title, 'Aurora Breeze');

    // 4. Cross-provider fallback matches ±15s duration across alternate provider
    final List<OnlineTrackResult> alternates = await aggregated
        .findAlternateSources(
          const OnlineTrackResult(
            providerId: OnlineSourceProviders.youtube,
            remoteId: 'yt-kesariya',
            title: 'Kesariya',
            artist: 'Arijit Singh',
            durationMs: 268000,
            encryptedMediaUrl: 'https://www.youtube.com/watch?v=yt-kesariya',
          ),
        );
    expect(alternates.single.remoteId, 'jio-kesariya');

    // 5. Partial provider error still surfaces healthy provider results
    jio.shouldThrow = true;
    final OnlineSearchPage partial = await aggregated.searchSongs(
      'Kesariya',
      sourceFilter: OnlineSearchSourceFilter.all,
    );
    expect(partial.items, isNotEmpty);
    expect(StrictQueryRelevanceFilter.tokenizeQuery('the song of'), <String>[
      'the',
      'song',
      'of',
    ]);

    // 6. Typo-tolerant relevance matching (`feell` -> `Feel`, prefix `feel` -> `Feeling`, 1-edit `feal` -> `Feel`)
    const List<OnlineTrackResult> typoCandidates = <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'feel-1',
        title: 'Feel My Love',
        artist: 'KK',
        album: 'Arya',
        encryptedMediaUrl: 'enc-feel-1',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'feel-2',
        title: 'Feeling Good',
        artist: 'Nina Simone',
        encryptedMediaUrl: 'enc-feel-2',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'junk-99',
        title: 'Completely Unrelated Dancefloor',
        artist: 'Random DJ',
        encryptedMediaUrl: 'enc-junk-99',
      ),
    ];

    final List<OnlineTrackResult> repeatedMatches =
        StrictQueryRelevanceFilter.filterMergeAndRank('feell', typoCandidates);
    expect(
      repeatedMatches.map((OnlineTrackResult t) => t.title),
      containsAll(<String>['Feel My Love', 'Feeling Good']),
    );
    expect(
      repeatedMatches.any((OnlineTrackResult t) => t.remoteId == 'junk-99'),
      isFalse,
    );

    final List<OnlineTrackResult> oneEditMatches =
        StrictQueryRelevanceFilter.filterMergeAndRank('feal', typoCandidates);
    expect(
      oneEditMatches.any((OnlineTrackResult t) => t.title == 'Feel My Love'),
      isTrue,
    );

    expect(
      StrictQueryRelevanceFilter.filterMergeAndRank('qzxwvut', typoCandidates),
      isEmpty,
    );
  });

  test('3-tier studio partitioning locks official consensus tracks at #1, pushes remixes/8D/covers/karaoke to Tier 3 bottom, and promotes explicit variant searches', () {
    final List<OnlineTrackResult> noisyPool = <OnlineTrackResult>[
      // Exact-title fan remix & slowed & 8D & cover & karaoke
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-remix-1',
        title: 'Blinding Lights Remix',
        artist: 'Club DJ',
        durationMs: 210000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=r1',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-slowed-1',
        title: 'Blinding Lights (Slowed + Reverb)',
        artist: 'Slowed Vibes',
        durationMs: 225000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=s1',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-slowed-dup',
        title: 'Blinding Lights (Slowed + Reverb) [Full Video Song]',
        artist: 'Slowed Edits',
        durationMs: 228000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=s2',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-8d',
        title: 'Blinding Lights 8D',
        artist: '8D Beats',
        durationMs: 205000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=8d',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-cover',
        title: 'Blinding Lights Cover',
        artist: 'Acoustic Cover Channel',
        durationMs: 195000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=cov',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'yt-karaoke',
        title: 'Blinding Lights Karaoke',
        artist: 'Karaoke Star',
        durationMs: 200000,
        encryptedMediaUrl: 'https://youtube.com/watch?v=kar',
      ),
      // Tier 2 secondary official acoustic
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-unplugged',
        title: 'Blinding Lights (Unplugged)',
        artist: 'The Weeknd',
        durationMs: 198000,
        encryptedMediaUrl: 'enc-unplugged',
      ),
      // Same Tier 1 official studio track across 3 studio catalogs (should merge to 1 top row)
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.deezer,
        remoteId: 'dz-bl',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        album: 'After Hours',
        durationMs: 200040,
        popularityRank: 980000,
        artworkUrl:
            'https://e-cdns-images.dzcdn.net/images/cover/dz/500x500.jpg',
        encryptedMediaUrl: 'deezer::bl',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.itunes,
        remoteId: 'it-bl',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        album: 'After Hours',
        durationMs: 200040,
        artworkUrl: 'https://is1-mzstatic.com/1000x1000bb.jpg',
        encryptedMediaUrl: 'itunes::bl',
      ),
      const OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'js-bl',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        album: 'After Hours',
        durationMs: 200000,
        artworkUrl: 'https://c.saavncdn.com/bl/150x150.jpg',
        encryptedMediaUrl: 'enc-js-bl',
      ),
    ];

    final List<OnlineTrackResult> normal =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'blinding lights',
          noisyPool,
        );

    // Merged official track appears ONCE at #1 with consensus + high-res art + rank
    expect(normal.first.title, 'Blinding Lights');
    expect(normal.first.providerId, OnlineSourceProviders.jiosaavn);
    expect(normal.first.artworkUrl, 'https://is1-mzstatic.com/1000x1000bb.jpg');
    expect(normal.first.popularityRank, 980000);
    expect(
      normal
          .where((OnlineTrackResult t) => t.title == 'Blinding Lights')
          .length,
      1,
    );

    // Tier 2 acoustic appears strictly after Tier 1 and before Tier 3 remixes
    expect(normal[1].title, 'Blinding Lights (Unplugged)');
    expect(normal[1].remoteId, 'js-unplugged');

    // Duplicate slowed uploads collapsed & Tier 3 strictly pushed to bottom
    final int tier3Start = normal.indexWhere(
      (OnlineTrackResult t) =>
          StrictQueryRelevanceFilter.classifyTier('blinding lights', t) ==
          SearchResultTier.derivativeRemix,
    );
    expect(tier3Start, 2);
    expect(
      normal.where((OnlineTrackResult t) => t.title.contains('Slowed')).length,
      1,
    );

    // Partitioning keeps Top result Tier 1 & moves Tier 3 into bottom remixes
    final part = StrictQueryRelevanceFilter.partitionByTier(
      'blinding lights',
      normal,
    );
    expect(part.hasTier1TopResult, isTrue);
    expect(part.topResult?.title, 'Blinding Lights');
    expect(part.songs.map((t) => t.title), <String>[
      'Blinding Lights (Unplugged)',
    ]);
    expect(part.remixes.length, greaterThanOrEqualTo(4));
    expect(
      part.remixes.every(
        (OnlineTrackResult t) =>
            StrictQueryRelevanceFilter.classifyTier('blinding lights', t) ==
            SearchResultTier.derivativeRemix,
      ),
      isTrue,
    );

    // Explicit variant search promotes matching variant cleanly
    final List<OnlineTrackResult> remixSearch =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'blinding lights remix',
          noisyPool,
        );
    expect(remixSearch.first.title, 'Blinding Lights Remix');

    final List<OnlineTrackResult> slowedSearch =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'blinding lights slowed',
          noisyPool,
        );
    expect(slowedSearch.first.title, contains('Slowed + Reverb'));
  });

  test('VerifiedTrackMatcher supports 2-tier matching, label-channel artist-in-title, noise normalization, and strict variant blocking', () {
    // 1. Noise stripping + label channel with artist inside title -> Tier 1
    final TrackMatchEvaluation? labelMatch = VerifiedTrackMatcher.evaluate(
      title: 'Kesariya (From "Brahmastra") [4K]',
      artist: 'Arijit Singh',
      album: 'Brahmastra',
      durationMs: 268000,
      candidateTitle: 'Kesariya (Official Video) (Lyrical) (Full Song) [HD] | Arijit Singh feat. Pritam',
      candidateArtist: 'Sony Music India',
      candidateDurationMs: 274000, // +6s within Tier 1 ±12s
    );
    expect(labelMatch, isNotNull);
    expect(labelMatch!.tier, TrackMatchTier.tier1HighConfidence);

    // 2. Tier 2 broad match with ±15-25s intro/outro on official label channel
    final TrackMatchEvaluation? tier2Video = VerifiedTrackMatcher.evaluate(
      title: 'Arabic Kuthu',
      artist: 'Anirudh Ravichander',
      album: 'Beast',
      durationMs: 280000,
      candidateTitle:
          'Arabic Kuthu - Full Video Song | Beast | Thalapathy Vijay',
      candidateArtist: 'Sun TV',
      candidateDurationMs: 302000, // +22s within Tier 2 ±35s
    );
    expect(tier2Video, isNotNull);
    expect(tier2Video!.tier, TrackMatchTier.tier2BroadFallback);

    // 3. Variants always rejected across all tiers unless requested
    for (final String variant in const <String>[
      'Cover',
      'Remix',
      'Slowed + Reverb',
      'Karaoke',
      '8D Audio',
      'Lo-Fi',
      'Instrumental',
      'Ringtone',
      'WhatsApp Status',
      'Shorts',
      'Mashup',
      'Live',
    ]) {
      expect(
        VerifiedTrackMatcher.evaluate(
          title: 'Kesariya',
          artist: 'Arijit Singh',
          durationMs: 268000,
          candidateTitle: 'Kesariya ($variant) | Arijit Singh',
          candidateArtist: 'Sony Music India',
          candidateDurationMs: 268000,
        ),
        isNull,
        reason: 'Expected variant "$variant" to be rejected',
      );
    }

    // 4. Unrelated single-word expansions rejected even on label channels
    expect(
      VerifiedTrackMatcher.evaluate(
        title: 'Stay',
        artist: 'The Kid LAROI',
        durationMs: 141000,
        candidateTitle: 'Stay With Me (Official Video)',
        candidateArtist: 'Universal Music',
        candidateDurationMs: 172000,
      ),
      isNull,
    );
  });

  test('AggregatedOnlineMusicProvider runs multi-query fallback and queries all NewPipe services when primary query returns no match', () async {
    final _QueryCapturingJioSaavn jio = _QueryCapturingJioSaavn();
    final _FakeYouTubeCatalogGateway ytCatalog = _FakeYouTubeCatalogGateway()
      ..searchEntries = const <YouTubeCatalogEntry>[];
    final _FakeNewPipeProvider newPipe = _FakeNewPipeProvider(
      onSearch: (String query, String service) {
        if (service == 'ytmusic_videos' && query.contains('official audio')) {
          return const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.newpipe,
              remoteId: 'np-fallback-vid',
              title: 'Nuvvunte Chaley (Lyrical) | Kiran Abbavaram',
              artist: 'Sony Music South',
              durationMs: 235000, // +20s intro/outro -> Tier 2
              encryptedMediaUrl: 'https://www.youtube.com/watch?v=npfallback1',
            ),
          ];
        }
        return const <OnlineTrackResult>[];
      },
    );

    final AggregatedOnlineMusicProvider aggregated =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: jio,
          youTubeProvider: YouTubeOnlineMusicProvider(
            gateway: ytCatalog,
            streamResolver: YouTubeStreamResolver(
              gateway: _StubYouTubeGateway(),
            ),
          ),
          newPipeProvider: newPipe,
        );

    final List<OnlineTrackResult> alternates = await aggregated
        .findAlternateSources(
          const OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'seed-1',
            title: 'Nuvvunte Chaley',
            artist: 'Anirudh Ravichander',
            album: 'Kiran',
            durationMs: 215000,
            encryptedMediaUrl: 'enc-seed-1',
          ),
        );

    expect(jio.queries.first, 'nuvvunte chaley anirudh ravichander');
    expect(
      jio.queries,
      contains('nuvvunte chaley anirudh ravichander official audio'),
    );
    expect(jio.queries, contains('nuvvunte chaley kiran'));
    expect(jio.queries, contains('nuvvunte chaley'));
    expect(
      newPipe.servicesQueried,
      containsAll(<String>[
        'ytmusic_songs',
        'ytmusic_videos',
        'youtube',
        'soundcloud',
        'bandcamp',
      ]),
    );
    expect(alternates.map((t) => t.remoteId), <String>['np-fallback-vid']);
  });

  test('StrictQueryRelevanceFilter ranks high-play JioSaavn & consensus hits above obscure homonyms (Husn, Jhol, Pasoori)', () {
    final List<OnlineTrackResult> husnRanked =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'Husn',
          const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'js-surjit',
              title: 'Husn',
              artist: 'Surjit Khan',
              popularityRank: 45000,
              encryptedMediaUrl: 'enc-surjit',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'js-anuv',
              title: 'Husn',
              artist: 'Anuv Jain',
              popularityRank: 240000000,
              encryptedMediaUrl: 'enc-anuv',
            ),
          ],
        );
    expect(husnRanked.first.artist, 'Anuv Jain');

    final List<OnlineTrackResult> jholRanked =
        StrictQueryRelevanceFilter.filterMergeAndRank(
          'Jhol',
          const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'js-revel',
              title: 'Jhol',
              artist: 'Revel',
              popularityRank: 12000,
              encryptedMediaUrl: 'enc-revel',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.ytMusic,
              remoteId: 'ytm-maanu',
              title: 'Jhol',
              artist: 'Maanu, Annural Khalid',
              encryptedMediaUrl: 'https://www.youtube.com/watch?v=jholMaanu11',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.deezer,
              remoteId: 'dz-maanu',
              title: 'Jhol',
              artist: 'Maanu, Annural Khalid',
              popularityRank: 820000,
              encryptedMediaUrl: 'deezer::Jhol::Maanu::265000::1',
            ),
          ],
        );
    expect(jholRanked.first.artist, 'Maanu, Annural Khalid');
  });

  test('VerifiedTrackMatcher Tier 2 rejects mismatched artist even on official label channels, rejects extra variants, and extracts Coke Studio primaryTitle', () {
    // Conflicting artist on T-Series (without matching album) is rejected.
    expect(
      VerifiedTrackMatcher.evaluate(
        title: 'Jhol',
        artist: 'Maanu, Annural Khalid',
        durationMs: 265000,
        candidateTitle: 'Jhol',
        candidateArtist: 'T-Series',
        candidateDurationMs: 265000,
      ),
      isNull,
    );

    // Standalone "OFFICIAL" uploader does not grant official-label trust.
    expect(
      VerifiedTrackMatcher.isOfficialOrLabelChannel('Mankuz Music OFFICIAL'),
      isFalse,
    );
    expect(
      VerifiedTrackMatcher.isOfficialOrLabelChannel('Coke Studio'),
      isTrue,
    );

    // Extended variant guard rejects Sped Up / Nightcore / Unplugged / Piano Version.
    for (final String variant in const <String>[
      'Sped Up',
      'Nightcore',
      'Unplugged',
      'Piano Version',
    ]) {
      expect(
        VerifiedTrackMatcher.evaluate(
          title: 'Pasoori',
          artist: 'Ali Sethi',
          durationMs: 224000,
          candidateTitle: 'Pasoori ($variant)',
          candidateArtist: 'Ali Sethi',
          candidateDurationMs: 224000,
        ),
        isNull,
        reason: 'Expected $variant to be rejected',
      );
    }

    // Coke Studio pipe-delimited title resolves primaryTitle to the song name.
    expect(
      VerifiedTrackMatcher.primaryTitle(
        'Coke Studio | Season 14 | Pasoori | Ali Sethi x Shae Gill',
      ),
      'pasoori',
    );
  });

  test('AggregatedOnlineMusicProvider cross-falls back youtube -> newpipe and bridges catalog-only deezer/itunes items', () async {
    final _FakeJioSaavn jio = _FakeJioSaavn();
    final _FakeYouTubeCatalogGateway ytCatalog = _FakeYouTubeCatalogGateway();
    final _StubFailYouTubeResolver failingYtResolver =
        _StubFailYouTubeResolver();
    final _RescuingNewPipeProvider rescuingNewPipe = _RescuingNewPipeProvider();

    final AggregatedOnlineMusicProvider aggregated =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: jio,
          youTubeProvider: YouTubeOnlineMusicProvider(
            gateway: ytCatalog,
            streamResolver: failingYtResolver,
          ),
          newPipeProvider: rescuingNewPipe,
        );

    // 1. ytmusic/youtube failure automatically falls back to NewPipe on same watch URL.
    final ResolvedAudioStream rescued = await aggregated.resolvePlayableStream(
      'https://www.youtube.com/watch?v=jhol1234567',
      AudioQualityMode.balanced,
      sourceProvider: OnlineSourceProviders.ytMusic,
    );
    expect(rescued.streamUri.toString(), 'https://np.example/audio.m4a');

    // 2. Catalog-only deezer item transparently bridges to a verified playable source.
    rescuingNewPipe.searchHits = const <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.newpipe,
        remoteId: 'np-pasoori',
        title: 'Pasoori',
        artist: 'Ali Sethi, Shae Gill',
        durationMs: 224000,
        encryptedMediaUrl: 'https://www.youtube.com/watch?v=pasoori1234',
      ),
    ];
    final ResolvedAudioStream bridged = await aggregated.resolvePlayableStream(
      'deezer::Pasoori::Ali Sethi::224000::99',
      AudioQualityMode.balanced,
      sourceProvider: OnlineSourceProviders.deezer,
    );
    expect(bridged.streamUri.toString(), 'https://np.example/audio.m4a');
  });

  test('typo-tolerant artist search retains official songs with zero title overlap and preserves 3-tier order', () {
    const List<OnlineTrackResult> catalog = <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'rmx-1',
        title: 'Kesariya (Slowed + Reverb)',
        artist: 'LoFi Fan Edits',
        durationMs: 245000,
        encryptedMediaUrl: 'https://www.youtube.com/watch?v=rmx1',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'j-tum',
        title: 'Tum Hi Ho',
        artist: 'Arijit Singh',
        album: 'Aashiqui 2',
        durationMs: 262000,
        popularityRank: 120000000,
        encryptedMediaUrl: 'enc-tum',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'j-hukum',
        title: 'Hukum',
        artist: 'Anirudh Ravichander',
        album: 'Jailer',
        durationMs: 207000,
        popularityRank: 95000000,
        encryptedMediaUrl: 'enc-hukum',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'j-shape',
        title: 'Shape of You',
        artist: 'Ed Sheeran',
        album: 'Divide',
        durationMs: 234000,
        popularityRank: 150000000,
        encryptedMediaUrl: 'enc-shape',
      ),
      OnlineTrackResult(
        providerId: OnlineSourceProviders.jiosaavn,
        remoteId: 'j-badguy',
        title: 'Bad Guy',
        artist: 'Billie Eilish',
        album: 'When We All Fall Asleep',
        durationMs: 194000,
        popularityRank: 110000000,
        encryptedMediaUrl: 'enc-badguy',
      ),
    ];

    // 1-edit ("arjit"), collapsed ("arijiit"), and artist hits with 0 title words:
    for (final String q in <String>['arjit singh', 'arijiit singh']) {
      final List<OnlineTrackResult> ranked =
          StrictQueryRelevanceFilter.filterMergeAndRank(q, catalog);
      expect(ranked.map((t) => t.title), contains('Tum Hi Ho'));
      final part = StrictQueryRelevanceFilter.partitionByTier(q, ranked);
      expect(part.topResult?.title, 'Tum Hi Ho');
      expect(part.hasTier1TopResult, isTrue);
    }

    // Prefix ("anirud"), 2-edit 7+ token ("ed sheren"), 1-edit ("elish"):
    expect(
      StrictQueryRelevanceFilter.filterMergeAndRank(
        'anirud',
        catalog,
      ).map((t) => t.title),
      contains('Hukum'),
    );
    expect(
      StrictQueryRelevanceFilter.filterMergeAndRank(
        'ed sheren',
        catalog,
      ).map((t) => t.title),
      contains('Shape of You'),
    );
    expect(
      StrictQueryRelevanceFilter.filterMergeAndRank(
        'elish',
        catalog,
      ).map((t) => t.title),
      contains('Bad Guy'),
    );
  });

  test('AggregatedOnlineMusicProvider expands canonical artist top songs on misspelled artist query', () async {
    final _RoutingJioSaavn jio = _RoutingJioSaavn(
      onSearch: (String q) {
        if (q.toLowerCase() == 'arjit singh') {
          return const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'j-sparse',
              title: 'Tum Hi Ho',
              artist: 'Arijit Singh',
              album: 'Aashiqui 2',
              durationMs: 262000,
              popularityRank: 120000000,
              encryptedMediaUrl: 'enc-tum',
            ),
          ];
        }
        if (q.toLowerCase().contains('arijit singh')) {
          return const <OnlineTrackResult>[
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'j-kesariya',
              title: 'Kesariya',
              artist: 'Arijit Singh',
              album: 'Brahmastra',
              durationMs: 268000,
              popularityRank: 215000000,
              encryptedMediaUrl: 'enc-kesariya',
            ),
            OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'j-channa',
              title: 'Channa Mereya',
              artist: 'Arijit Singh',
              album: 'Ae Dil Hai Mushkil',
              durationMs: 289000,
              popularityRank: 160000000,
              encryptedMediaUrl: 'enc-channa',
            ),
          ];
        }
        return const <OnlineTrackResult>[];
      },
    );
    final AggregatedOnlineMusicProvider aggregated =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: jio,
          youTubeProvider: YouTubeOnlineMusicProvider(
            gateway: _FakeYouTubeCatalogGateway(),
            streamResolver: _StubFailYouTubeResolver(),
          ),
        );

    final OnlineSearchPage page = await aggregated.searchSongs('arjit singh');
    expect(page.correctedQuery, 'Arijit Singh');
    expect(
      page.items.map((t) => t.title),
      containsAll(<String>['Tum Hi Ho', 'Kesariya', 'Channa Mereya']),
    );
    expect(page.artists.first.name, 'Arijit Singh');
    expect(jio.queries.any((String q) => q == 'Arijit Singh'), isTrue);
  });

  test('fetchTrendingTracks forceRefresh bypasses _trendingCache and updates expiry only on non-empty results', () async {
    DateTime fakeNow = DateTime.utc(2026, 12, 24, 12, 0);
    final _FakeDeezerChartProvider deezer = _FakeDeezerChartProvider(
      <OnlineTrackResult>[
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-chart-1',
          title: 'Chart Song One',
          artist: 'Artist One',
          durationMs: 200000,
          encryptedMediaUrl: 'deezer::Chart Song One::Artist One::200000::1',
        ),
      ],
    );
    final _EmptyYtMusicChartProvider ytMusic = _EmptyYtMusicChartProvider();
    final _RoutingJioSaavn jio = _RoutingJioSaavn(
      onSearch: (_) => const <OnlineTrackResult>[],
    );
    final AggregatedOnlineMusicProvider aggregated =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: jio,
          youTubeProvider: YouTubeOnlineMusicProvider(),
          deezerProvider: deezer,
          ytMusicProvider: ytMusic,
          nowProvider: () => fakeNow,
        );
    addTearDown(aggregated.close);

    // 1. Initial fetch populates cache
    final List<OnlineTrackResult> initial = await aggregated
        .fetchTrendingTracks(limit: 16);
    expect(initial.map((OnlineTrackResult t) => t.title), <String>[
      'Chart Song One',
    ]);
    expect(deezer.fetchCalls, 1);

    // 2. Subsequent call within 15 minutes hits cache
    fakeNow = fakeNow.add(const Duration(minutes: 10));
    final List<OnlineTrackResult> cached = await aggregated.fetchTrendingTracks(
      limit: 16,
    );
    expect(cached.single.title, 'Chart Song One');
    expect(deezer.fetchCalls, 1);

    // 3. Forced refresh that returns empty preserves prior cache
    deezer.response = const <OnlineTrackResult>[];
    final List<OnlineTrackResult> emptyForce = await aggregated
        .fetchTrendingTracks(limit: 16, forceRefresh: true);
    expect(emptyForce, isEmpty);
    expect(deezer.fetchCalls, 2);
    final List<OnlineTrackResult> stillCached = await aggregated
        .fetchTrendingTracks(limit: 16);
    expect(stillCached.single.title, 'Chart Song One');
    expect(deezer.fetchCalls, 2);

    // 4. Forced refresh with non-empty results overwrites cache & resets 15m TTL
    deezer.response = const <OnlineTrackResult>[
      OnlineTrackResult(
        providerId: OnlineSourceProviders.deezer,
        remoteId: 'dz-chart-2',
        title: 'Chart Song Two',
        artist: 'Artist Two',
        durationMs: 210000,
        encryptedMediaUrl: 'deezer::Chart Song Two::Artist Two::210000::2',
      ),
    ];
    final List<OnlineTrackResult> updated = await aggregated
        .fetchTrendingTracks(limit: 16, forceRefresh: true);
    expect(updated.single.title, 'Chart Song Two');
    expect(deezer.fetchCalls, 3);

    fakeNow = fakeNow.add(const Duration(minutes: 12));
    final List<OnlineTrackResult> cachedUpdated = await aggregated
        .fetchTrendingTracks(limit: 16);
    expect(cachedUpdated.single.title, 'Chart Song Two');
    expect(deezer.fetchCalls, 3);
  });

  test(
    'fetchTrendingTracks forceRefresh bypasses _trendingCache and updates expiry only on non-empty results',
    () async {
      DateTime fakeNow = DateTime.utc(2026, 12, 24, 12, 0);
      final _FakeDeezerChartProvider deezer = _FakeDeezerChartProvider(
        <OnlineTrackResult>[
          const OnlineTrackResult(
            providerId: OnlineSourceProviders.deezer,
            remoteId: 'dz-chart-1',
            title: 'Chart Song One',
            artist: 'Artist One',
            durationMs: 200000,
            encryptedMediaUrl: 'deezer::Chart Song One::Artist One::200000::1',
          ),
        ],
      );
      final _EmptyYtMusicChartProvider ytMusic = _EmptyYtMusicChartProvider();
      final _RoutingJioSaavn jio = _RoutingJioSaavn(
        onSearch: (_) => const <OnlineTrackResult>[],
      );
      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: jio,
            youTubeProvider: YouTubeOnlineMusicProvider(),
            deezerProvider: deezer,
            ytMusicProvider: ytMusic,
            nowProvider: () => fakeNow,
          );
      addTearDown(aggregated.close);

      // 1. Initial fetch populates cache
      final List<OnlineTrackResult> initial =
          await aggregated.fetchTrendingTracks(limit: 16);
      expect(initial.map((OnlineTrackResult t) => t.title), <String>[
        'Chart Song One',
      ]);
      expect(deezer.fetchCalls, 1);

      // 2. Subsequent call within 15 minutes hits cache
      fakeNow = fakeNow.add(const Duration(minutes: 10));
      final List<OnlineTrackResult> cached =
          await aggregated.fetchTrendingTracks(limit: 16);
      expect(cached.single.title, 'Chart Song One');
      expect(deezer.fetchCalls, 1);

      // 3. Forced refresh that returns empty preserves prior cache
      deezer.response = const <OnlineTrackResult>[];
      final List<OnlineTrackResult> emptyForce =
          await aggregated.fetchTrendingTracks(limit: 16, forceRefresh: true);
      expect(emptyForce, isEmpty);
      expect(deezer.fetchCalls, 2);
      final List<OnlineTrackResult> stillCached =
          await aggregated.fetchTrendingTracks(limit: 16);
      expect(stillCached.single.title, 'Chart Song One');
      expect(deezer.fetchCalls, 2);

      // 4. Forced refresh with non-empty results overwrites cache & resets 15m TTL
      deezer.response = const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-chart-2',
          title: 'Chart Song Two',
          artist: 'Artist Two',
          durationMs: 210000,
          encryptedMediaUrl: 'deezer::Chart Song Two::Artist Two::210000::2',
        ),
      ];
      final List<OnlineTrackResult> updated =
          await aggregated.fetchTrendingTracks(limit: 16, forceRefresh: true);
      expect(updated.single.title, 'Chart Song Two');
      expect(deezer.fetchCalls, 3);

      fakeNow = fakeNow.add(const Duration(minutes: 12));
      final List<OnlineTrackResult> cachedUpdated =
          await aggregated.fetchTrendingTracks(limit: 16);
      expect(cachedUpdated.single.title, 'Chart Song Two');
      expect(deezer.fetchCalls, 3);
    },
  );

  test(
    'StrictQueryRelevanceFilter drops Shorts/status/trailer/jukebox junk, supports dotted initials & album intent queries, and keeps soundtrack tracks in Songs',
    () {
      const List<OnlineTrackResult> noisyPool = <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'junk-short',
          title: 'Jailer Hukum WhatsApp Status #shorts',
          artist: 'Reels Hub',
          durationMs: 42000,
          encryptedMediaUrl: 'https://www.youtube.com/shorts/abc12345678',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'junk-trailer',
          title: 'Jailer Official Trailer | Rajinikanth',
          artist: 'Sun TV',
          durationMs: 145000,
          encryptedMediaUrl: 'https://www.youtube.com/watch?v=trl12345678',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.youtube,
          remoteId: 'junk-jukebox',
          title: 'Jailer Full Album Jukebox',
          artist: 'Sun TV',
          durationMs: 1100000,
          encryptedMediaUrl: 'https://www.youtube.com/watch?v=jb123456789',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-hukum',
          title: 'Hukum',
          artist: 'Anirudh Ravichander',
          album: 'Jailer',
          durationMs: 207000,
          popularityRank: 110000000,
          encryptedMediaUrl: 'enc-hukum',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-kaavaalaa',
          title: 'Kaavaalaa',
          artist: 'Anirudh Ravichander, Shilpa Rao',
          album: 'Jailer',
          durationMs: 190000,
          popularityRank: 150000000,
          encryptedMediaUrl: 'enc-kaavaalaa',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-munbe',
          title: 'Munbe Vaa',
          artist: 'A.R. Rahman, Shreya Ghoshal',
          album: 'Sillunu Oru Kaadhal',
          durationMs: 360000,
          popularityRank: 95000000,
          encryptedMediaUrl: 'enc-munbe',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'js-moon',
          title: 'Moonshadow',
          artist: 'Cat Stevens',
          album: 'Teaser',
          durationMs: 170000,
          popularityRank: 30000000,
          encryptedMediaUrl: 'enc-moon',
        ),
      ];

      // Movie/album wrapper query keeps official soundtrack tracks and drops Shorts/trailers/jukeboxes.
      final List<OnlineTrackResult> jailerTracks =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'Jailer movie',
            noisyPool,
          );
      expect(
        jailerTracks.map((OnlineTrackResult t) => t.title),
        containsAll(<String>['Kaavaalaa', 'Hukum']),
      );
      expect(
        jailerTracks.any((OnlineTrackResult t) => t.remoteId.startsWith('junk-')),
        isFalse,
      );

      final part = StrictQueryRelevanceFilter.partitionByTier(
        'Jailer movie',
        jailerTracks,
      );
      expect(
        <String>[
          if (part.topResult != null) part.topResult!.title,
          ...part.songs.map((OnlineTrackResult t) => t.title),
        ],
        containsAll(<String>['Kaavaalaa', 'Hukum']),
      );
      final highlights = StrictQueryRelevanceFilter.deriveHighlights(
        jailerTracks,
        query: 'Jailer movie',
      );
      expect(highlights.albums.first.title, 'Jailer');

      // Dotted artist initials match cleanly (`"ar rahman"` -> `"A.R. Rahman"`).
      final List<OnlineTrackResult> arrTracks =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'ar rahman',
            noisyPool,
          );
      expect(arrTracks.map((OnlineTrackResult t) => t.title), contains('Munbe Vaa'));

      // Real album named "Teaser" stays intact (title/artist check only).
      final List<OnlineTrackResult> moonTracks =
          StrictQueryRelevanceFilter.filterMergeAndRank(
            'Moonshadow',
            noisyPool,
          );
      expect(moonTracks.map((OnlineTrackResult t) => t.title), contains('Moonshadow'));
    },
  );

  test(
    'AggregatedOnlineMusicProvider expands Deezer albums and promotes LRCLIB lyric-snippet matches above noisy partial hits',
    () async {
      final _RoutingJioSaavn jio = _RoutingJioSaavn(
        onSearch: (String q) {
          final String lower = q.toLowerCase();
          if (lower.contains('save your tears')) {
            return const <OnlineTrackResult>[
              OnlineTrackResult(
                providerId: OnlineSourceProviders.jiosaavn,
                remoteId: 'js-save-tears',
                title: 'Save Your Tears',
                artist: 'The Weeknd',
                album: 'After Hours',
                durationMs: 215000,
                popularityRank: 180000000,
                encryptedMediaUrl: 'enc-save-tears',
              ),
            ];
          }
          if (lower.contains('dancing in a crowded room')) {
            // Simulate noisy partial word hits from general search.
            return const <OnlineTrackResult>[
              OnlineTrackResult(
                providerId: OnlineSourceProviders.youtube,
                remoteId: 'yt-noise-1',
                title: 'Dancing In The Crowded Room Beats',
                artist: 'Random Mix',
                durationMs: 180000,
                encryptedMediaUrl: 'https://www.youtube.com/watch?v=noise1',
              ),
            ];
          }
          return const <OnlineTrackResult>[];
        },
      );

      final _AlbumExpandingDeezerProvider deezer =
          _AlbumExpandingDeezerProvider();
      final LrclibLyricsService lyrics = LrclibLyricsService(
        httpClientFactory: () => MockClient((http.Request req) async {
          return http.Response(
            jsonEncode(<Map<String, Object?>>[
              <String, Object?>{
                'trackName': 'Wrong Title Song',
                'artistName': 'Other Artist',
                'plainLyrics': 'Unrelated verse text here',
              },
              <String, Object?>{
                'trackName': 'Save Your Tears',
                'artistName': 'The Weeknd',
                'syncedLyrics': '[00:05.00] I saw you dancing in a crowded room',
              },
            ]),
            200,
          );
        }),
      );

      final _FakeYouTubeCatalogGateway emptyYt = _FakeYouTubeCatalogGateway();
      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: jio,
            youTubeProvider: YouTubeOnlineMusicProvider(gateway: emptyYt),
            deezerProvider: deezer,
            lyricsService: lyrics,
          );
      addTearDown(aggregated.close);

      // 1. Lyric snippet prioritizes LRCLIB entry containing the lyrics and puts
      // the verified song at #1 Top result ahead of noisy partial hits.
      final OnlineSearchPage lyricPage = await aggregated.searchSongs(
        'i saw you dancing in a crowded room',
      );
      expect(lyricPage.items, isNotEmpty);
      expect(lyricPage.items.first.title, 'Save Your Tears');

      // 2. Movie/album search expands matching Deezer album tracklist cleanly.
      final OnlineSearchPage albumPage = await aggregated.searchSongs(
        'After Hours',
      );
      expect(
        albumPage.items.map((OnlineTrackResult t) => t.title),
        containsAll(<String>['Blinding Lights', 'After Hours', 'In Your Eyes']),
      );
      expect(deezer.albumFetchCalls, 1);
    },
  );
}

class _AlbumExpandingDeezerProvider extends DeezerMusicProvider {
  int albumFetchCalls = 0;

  @override
  Future<List<OnlineTrackResult>> searchSongs(
    String query, {
    int limit = 25,
  }) async {
    if (query.toLowerCase().contains('after hours')) {
      return const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-ah-1',
          title: 'After Hours',
          artist: 'The Weeknd',
          album: 'After Hours',
          albumId: '137217782',
          durationMs: 361000,
          popularityRank: 920000,
          encryptedMediaUrl: 'deezer::After Hours::The Weeknd::361000::1',
        ),
      ];
    }
    return const <OnlineTrackResult>[];
  }

  @override
  Future<List<OnlineTrackResult>> fetchAlbumTracks(String albumId) async {
    albumFetchCalls += 1;
    if (albumId == '137217782') {
      return const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-bl',
          title: 'Blinding Lights',
          artist: 'The Weeknd',
          album: 'After Hours',
          albumId: '137217782',
          durationMs: 200000,
          popularityRank: 990000,
          encryptedMediaUrl: 'deezer::Blinding Lights::The Weeknd::200000::2',
        ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.deezer,
          remoteId: 'dz-iye',
          title: 'In Your Eyes',
          artist: 'The Weeknd',
          album: 'After Hours',
          albumId: '137217782',
          durationMs: 237000,
          popularityRank: 880000,
          encryptedMediaUrl: 'deezer::In Your Eyes::The Weeknd::237000::3',
        ),
      ];
    }
    return const <OnlineTrackResult>[];
  }
}

class _FakeDeezerChartProvider extends DeezerMusicProvider {
  _FakeDeezerChartProvider(this.response);

  List<OnlineTrackResult> response;
  int fetchCalls = 0;

  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async {
    fetchCalls += 1;
    return response;
  }
}

class _EmptyYtMusicChartProvider extends YtMusicProvider {
  @override
  Future<List<OnlineTrackResult>> fetchTrendingTracks({int limit = 20}) async =>
      const <OnlineTrackResult>[];
}

class _RoutingJioSaavn extends _FakeJioSaavn {
  _RoutingJioSaavn({required this.onSearch});

  final List<OnlineTrackResult> Function(String query) onSearch;
  final List<String> queries = <String>[];

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    queries.add(query);
    final List<OnlineTrackResult> hits = onSearch(query);
    return OnlineSearchPage(
      items: hits,
      page: page,
      hasMore: false,
      total: hits.length,
    );
  }
}

class _QueryCapturingJioSaavn extends _FakeJioSaavn {
  final List<String> queries = <String>[];

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    queries.add(query);
    return super.searchSongs(
      query,
      page: page,
      limit: limit,
      sourceFilter: sourceFilter,
    );
  }
}

class _FakeNewPipeProvider extends NewPipeMusicProvider {
  _FakeNewPipeProvider({required this.onSearch});

  final List<OnlineTrackResult> Function(String query, String service) onSearch;
  final Set<String> servicesQueried = <String>{};

  @override
  Future<List<OnlineTrackResult>> searchService(
    String query, {
    String service = 'ytmusic_songs',
    int limit = 15,
  }) async {
    servicesQueried.add(service);
    return onSearch(query, service);
  }
}

class _StubFailYouTubeResolver extends YouTubeStreamResolver {
  @override
  Future<ResolvedAudioStream> resolveAudioStream(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async {
    throw const StreamLinkException(
      'YouTube resolver failed',
      code: 'youtube_stream_error',
    );
  }
}

class _RescuingNewPipeProvider extends NewPipeMusicProvider {
  List<OnlineTrackResult> searchHits = const <OnlineTrackResult>[];

  @override
  Future<List<OnlineTrackResult>> searchService(
    String query, {
    String service = 'ytmusic_songs',
    int limit = 15,
  }) async => searchHits;

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    return ResolvedAudioStream(
      streamUri: Uri.parse('https://np.example/audio.m4a'),
      contentType: 'audio/mp4',
    );
  }
}
