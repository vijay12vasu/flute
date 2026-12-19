import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/services/user_taste_profile_service.dart';
import 'package:flute/online_music/aggregated_music_provider.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/online_music/online_music_provider.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flutter_test/flutter_test.dart';

Track _track(
  int id,
  String title,
  String artist, {
  int plays = 0,
  bool liked = false,
}) => Track(
  id: id,
  cloudAccountId: 1,
  cloudType: CloudProviderType.localDevice,
  remoteFileId: 'local-$id',
  title: title,
  artist: artist,
  isFavorite: liked,
  playCount: plays,
  hasCustomTitle: false,
  sourceType: TrackSourceTypes.local,
  inLibrary: true,
  excludedFromTaste: false,
  lyricsOffsetMs: 0,
  addedAt: DateTime(2025),
);

void main() {
  test('taste profile ranks played and liked artists and recognizes Tamil', () {
    final UserTasteProfile profile = UserTasteProfile.fromTracks(<Track>[
      _track(1, 'தமிழ் பாடல்', 'Artist One', plays: 8, liked: true),
      _track(2, 'Another Song', 'Artist Two', plays: 1),
    ]);

    expect(profile.isNewListener, isFalse);
    expect(profile.primaryArtist, 'Artist One');
    expect(profile.preferredLanguages, contains('Tamil'));
  });

  test(
    'buildTasteRadioQueue caps seed artist <= 2 and avoids back-to-back artist at #1 and #2',
    () async {
      final _StubRadioSource jio = _StubRadioSource(<OnlineTrackResult>[
        for (int i = 1; i <= 5; i++)
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'seed-$i',
            title: 'Seed Hit $i',
            artist: 'Alpha Artist',
            durationMs: 210000,
            encryptedMediaUrl: 'enc-seed-$i',
          ),
        for (int i = 1; i <= 3; i++)
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'beta-$i',
            title: 'Beta Track $i',
            artist: 'Beta Artist',
            durationMs: 205000,
            encryptedMediaUrl: 'enc-beta-$i',
          ),
        for (int i = 1; i <= 3; i++)
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'gamma-$i',
            title: 'Gamma Track $i',
            artist: 'Gamma Artist',
            durationMs: 198000,
            encryptedMediaUrl: 'enc-gamma-$i',
          ),
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'delta-1',
          title: 'Delta Track',
          artist: 'Delta Artist',
          durationMs: 200000,
          encryptedMediaUrl: 'enc-delta-1',
        ),
      ]);
      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: jio,
            youTubeProvider: YouTubeOnlineMusicProvider(),
          );
      addTearDown(aggregated.close);

      final List<OnlineTrackResult> radio = await aggregated
          .buildTasteRadioQueue(
            const OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'current-seed',
              title: 'Alpha Anthem',
              artist: 'Alpha Artist',
              durationMs: 215000,
              encryptedMediaUrl: 'enc-current',
            ),
            limit: 20,
            tasteArtists: const <String>['Beta Artist', 'Gamma Artist'],
          );

      expect(radio, isNotEmpty);
      final int seedCount = radio
          .where((OnlineTrackResult t) => t.artist == 'Alpha Artist')
          .length;
      expect(seedCount, lessThanOrEqualTo(2));
      if (radio.length >= 2) {
        expect(radio[0].artist, isNot(radio[1].artist));
      }
    },
  );

  test(
    'strict same-language Up Next: Tamil seed rejects Hindi/English mismatches even with English/Hindi history',
    () async {
      final _StubRadioSource mixedCatalog = _StubRadioSource(<OnlineTrackResult>[
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'en-leak-1',
          title: 'Starboy',
          artist: 'The Weeknd',
          language: 'english',
          durationMs: 220000,
          encryptedMediaUrl: 'enc-starboy',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'hi-leak-1',
          title: 'Tum Hi Ho',
          artist: 'Arijit Singh',
          language: 'hindi',
          durationMs: 245000,
          encryptedMediaUrl: 'enc-tumhiho',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-anirudh-1',
          title: 'Why This Kolaveri Di',
          artist: 'Anirudh Ravichander',
          language: 'tamil',
          durationMs: 242000,
          encryptedMediaUrl: 'enc-kolaveri',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-rahman-1',
          title: 'Munbe Vaa',
          artist: 'A.R. Rahman',
          language: 'tamil',
          durationMs: 265000,
          encryptedMediaUrl: 'enc-munbe',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-yuvan-1',
          title: 'Rowdy Baby',
          artist: 'Yuvan Shankar Raja',
          language: 'tamil',
          durationMs: 230000,
          encryptedMediaUrl: 'enc-yuvan',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-anirudh-2',
          title: 'Arabic Kuthu',
          artist: 'Anirudh Ravichander',
          language: 'tamil',
          durationMs: 238000,
          encryptedMediaUrl: 'enc-arabic',
        ),
        const OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'ta-anirudh-3',
          title: 'Hukum',
          artist: 'Anirudh Ravichander',
          language: 'tamil',
          durationMs: 215000,
          encryptedMediaUrl: 'enc-hukum',
        ),
      ]);
      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: mixedCatalog,
            youTubeProvider: YouTubeOnlineMusicProvider(),
          );
      addTearDown(aggregated.close);

      final List<OnlineTrackResult> radio = await aggregated
          .buildTasteRadioQueue(
            const OnlineTrackResult(
              providerId: OnlineSourceProviders.jiosaavn,
              remoteId: 'ta-seed',
              title: 'Vaathi Coming',
              artist: 'Anirudh Ravichander',
              language: 'tamil',
              durationMs: 229000,
              encryptedMediaUrl: 'enc-vaathi',
            ),
            limit: 20,
            tasteArtists: const <String>['Arijit Singh', 'The Weeknd'],
            preferredLanguages: const <String>['English'],
          );

      expect(radio, isNotEmpty);
      expect(
        radio.map((OnlineTrackResult t) => t.remoteId),
        isNot(contains('en-leak-1')),
      );
      expect(
        radio.map((OnlineTrackResult t) => t.remoteId),
        isNot(contains('hi-leak-1')),
      );
      for (final OnlineTrackResult t in radio) {
        expect(t.language, 'tamil');
      }
      final int seedArtistCount = radio
          .where((OnlineTrackResult t) => t.artist == 'Anirudh Ravichander')
          .length;
      expect(seedArtistCount, lessThanOrEqualTo(2));
      if (radio.length >= 2) {
        expect(radio[0].artist, isNot(radio[1].artist));
      }
    },
  );
}

class _StubRadioSource implements OnlineMusicProvider {
  _StubRadioSource(this.items);

  final List<OnlineTrackResult> items;

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async => OnlineSearchPage(
    items: items,
    page: page,
    hasMore: false,
    total: items.length,
  );

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://example.com/$encryptedMediaUrl.mp4')];

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://example.com/$encryptedMediaUrl.mp4');

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://example.com/$streamToken.mp4'),
  );

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) =>
      throw UnimplementedError();

  @override
  void clearCache() {}
}
