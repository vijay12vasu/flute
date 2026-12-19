import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/library_repository.dart';
import 'package:flute/core/database/playback_state_repository.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/features/library/audio_file_picker.dart';
import 'package:flute/features/player/presentation/now_playing_screen.dart';
import 'package:flute/features/search/presentation/search_screen.dart';
import 'package:flute/online_music/deezer/deezer_music_provider.dart';
import 'package:flute/online_music/musicbrainz/musicbrainz_provider.dart';
import 'package:flute/online_music/online_music.dart';
import 'package:flute/online_music/youtube/youtube_online_music_provider.dart';
import 'package:flute/online_music/ytmusic/yt_music_provider.dart';
import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/youtube/youtube_stream_resolver.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _MemSecureStorage implements SecureStorageService {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<void> clearAll() async => _data.clear();

  @override
  Future<void> delete({required String key}) async => _data.remove(key);

  @override
  Future<String?> read({required String key}) async => _data[key];

  @override
  Future<void> write({required String key, required String value}) async {
    _data[key] = value;
  }
}

class _StubCloudProvider implements CloudStorageProvider {
  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<CloudAccountProfile> signIn() async => const CloudAccountProfile(
    providerType: CloudProviderType.googleDrive,
    accountId: 'acc-v4',
    email: 'v4@gmail.com',
    displayName: 'V4 User',
    rootFolderId: 'root-v4',
  );

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => signIn();

  @override
  Future<void> signOut() async {}

  @override
  Future<String> ensureRootFolder() async => 'root-v4';

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => CloudAudioFile(
    remoteFileId: remoteFileId,
    cloudType: CloudProviderType.googleDrive,
    fileName: '$newTitle.mp3',
    title: newTitle,
  );

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      CloudStreamSource(
        streamUri: Uri.parse('https://example.com/$remoteFileId'),
      );

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: 15000000000);

  @override
  Future<String?> loadMetadataFile({required String fileName}) async => null;

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {}
}

class _NoopPicker implements AudioFilePicker {
  @override
  Future<List<CloudUploadRequest>> pickAudioFiles() async =>
      const <CloudUploadRequest>[];
}

class _TestAudioPlayer implements AudioPlayerAdapter {
  final StreamController<FluteProcessingState> _proc =
      StreamController<FluteProcessingState>.broadcast();
  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<Duration> _pos =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _buf =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _dur =
      StreamController<Duration?>.broadcast();
  final StreamController<AudioPlayerError> _err =
      StreamController<AudioPlayerError>.broadcast();

  bool _isPlaying = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 3);

  @override
  Stream<FluteProcessingState> get processingStateStream => _proc.stream;

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<Duration> get positionStream => _pos.stream;

  @override
  Stream<Duration> get bufferedPositionStream => _buf.stream;

  @override
  Stream<Duration?> get durationStream => _dur.stream;

  @override
  Stream<AudioPlayerError> get errorStream => _err.stream;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _position;

  @override
  Duration? get duration => _duration;

  @override
  bool get playing => _isPlaying;

  @override
  double get speed => 1.0;

  @override
  FluteProcessingState get processingState => FluteProcessingState.ready;

  @override
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  }) async {
    _position = initialPosition ?? Duration.zero;
    _proc.add(FluteProcessingState.ready);
    return _duration;
  }

  @override
  Future<void> play() async {
    _isPlaying = true;
    _playing.add(true);
  }

  @override
  Future<void> pause() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> stop() async {
    _isPlaying = false;
    _playing.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _pos.add(position);
  }

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> dispose() async {
    await _proc.close();
    await _playing.close();
    await _pos.close();
    await _buf.close();
    await _dur.close();
    await _err.close();
  }
}

class _TimeoutOnlineProvider implements OnlineMusicProvider {
  _TimeoutOnlineProvider({
    this.items = const <OnlineTrackResult>[],
    this.shouldThrowTimeout = false,
  });

  final List<OnlineTrackResult> items;
  final bool shouldThrowTimeout;

  @override
  String get providerId => 'timeout_stub';

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    if (shouldThrowTimeout) {
      throw TimeoutException('Simulated timeout', const Duration(seconds: 6));
    }
    return OnlineSearchPage(
      items: items,
      page: page,
      hasMore: false,
      total: items.length,
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async =>
      const <String>[];

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => <Uri>[Uri.parse('https://example.com/song.mp4')];

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async => Uri.parse('https://example.com/song.mp4');

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async =>
      ResolvedAudioStream(streamUri: Uri.parse('https://example.com/song.mp4'));

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async => const <OnlineTrackResult>[];

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async =>
      throw UnimplementedError();

  @override
  void clearCache() {}
}

class _UniqueImportOnlineProvider extends _TimeoutOnlineProvider {
  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    final String title = query.trim();
    final OnlineTrackResult track = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'import-${title.hashCode}',
      title: title,
      artist: 'Test Artist',
      encryptedMediaUrl: 'test-stream-${title.hashCode}',
    );
    return OnlineSearchPage(
      items: <OnlineTrackResult>[track],
      page: page,
      hasMore: false,
      total: 1,
    );
  }
}

class _FakeYouTubeOnline extends YouTubeOnlineMusicProvider {
  _FakeYouTubeOnline({this.shouldFail = false})
    : super(
        qualityProvider: () => AudioQualityMode.balanced,
        streamResolver: YouTubeStreamResolver(),
      );

  final bool shouldFail;

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    if (shouldFail) {
      throw TimeoutException('Simulated YT timeout');
    }
    return const OnlineSearchPage(
      items: <OnlineTrackResult>[],
      page: 1,
      hasMore: false,
      total: 0,
    );
  }
}

class _RaceJioSaavnProvider extends _TimeoutOnlineProvider {
  _RaceJioSaavnProvider()
    : super(
        items: const <OnlineTrackResult>[
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'pasoori-studio',
            title: 'Pasoori',
            artist: 'Ali Sethi',
            durationMs: 220000,
            encryptedMediaUrl: 'jiosaavn://pasoori-studio',
          ),
        ],
      );

  @override
  String get providerId => OnlineSourceProviders.jiosaavn;

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => ResolvedAudioStream(
    streamUri: Uri.parse('https://cdn.saavn.example/pasoori.mp4'),
    contentType: 'audio/mp4',
  );
}

class _HangingYouTubeOnline extends _FakeYouTubeOnline {
  _HangingYouTubeOnline();

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) => Completer<ResolvedAudioStream>().future;
}

class _FailingYouTubeOnline extends _FakeYouTubeOnline {
  _FailingYouTubeOnline();

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async => throw const OnlineMusicException(
    'No lower bitrate fallbacks remaining for YouTube track.',
    code: 'online_fallbacks_exhausted',
  );
}

class _EmptyStreamResolver implements StreamSourceResolver {
  @override
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) async =>
      null;

  @override
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) async =>
      CloudStreamSource(streamUri: Uri.parse('https://example.com/a.mp4'));

  @override
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  }) async =>
      CloudStreamSource(streamUri: Uri.parse('https://example.com/a.mp4'));
}

void main() {
  test(
    'parallel first-playable race lets JioSaavn beat a hung YouTube stream',
    () async {
      final AggregatedOnlineMusicProvider provider =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: _RaceJioSaavnProvider(),
            youTubeProvider: _HangingYouTubeOnline(),
          );
      const OnlineTrackResult seed = OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'video-pasoori',
        title: 'Pasoori (Official Video)',
        artist: 'Ali Sethi',
        durationMs: 221000,
        encryptedMediaUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      final Stopwatch elapsed = Stopwatch()..start();

      final ResolvedAudioStream stream = await provider
          .resolvePlayableTrack(seed, AudioQualityMode.balanced)
          .timeout(const Duration(seconds: 1));

      expect(stream.streamUri.host, 'cdn.saavn.example');
      expect(elapsed.elapsed, lessThan(const Duration(seconds: 1)));
    },
  );

  test(
    'exhausted YouTube bitrate path races over to JioSaavn immediately',
    () async {
      final AggregatedOnlineMusicProvider provider =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: _RaceJioSaavnProvider(),
            youTubeProvider: _FailingYouTubeOnline(),
          );
      const OnlineTrackResult seed = OnlineTrackResult(
        providerId: OnlineSourceProviders.youtube,
        remoteId: 'video-pasoori',
        title: 'Pasoori',
        artist: 'Ali Sethi',
        durationMs: 221000,
        encryptedMediaUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );

      final ResolvedAudioStream stream = await provider.resolvePlayableTrack(
        seed,
        AudioQualityMode.balanced,
      );

      expect(stream.streamUri.path, '/pasoori.mp4');
    },
  );

  test('public Spotify playlist import paginates all API items past 100', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final CloudProviderRegistry registry = CloudProviderRegistry(
      <CloudStorageProvider>[_StubCloudProvider()],
    );
    final LibraryRepository libraryRepo = LibraryRepository(
      database: db,
      registry: registry,
    );
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: registry,
    );
    final MockClient client = MockClient((http.Request request) async {
      if (request.url.host == 'open.spotify.com') {
        return http.Response(
          '<script id="__NEXT_DATA__">${jsonEncode(<String, Object>{
            'accessToken': 'anonymous-token',
            'props': <String, Object>{
              'pageProps': <String, Object>{
                'playlist': <String, Object>{
                  'name': 'Long Spotify List',
                  'trackList': <Object>[
                    <String, String>{'title': 'Embed fallback', 'subtitle': 'Artist'},
                  ],
                },
              },
            },
          })}</script>',
          200,
        );
      }
      final int offset = int.parse(request.url.queryParameters['offset']!);
      final int count = offset == 0 ? 100 : 25;
      return http.Response(
        jsonEncode(<String, Object>{
          'total': 125,
          'items': List<Map<String, Object>>.generate(
            count,
            (int index) => <String, Object>{
              'item': <String, Object>{
                'name': 'Spotify Song ${offset + index + 1}',
                'artists': <Map<String, String>>[
                  <String, String>{'name': 'Artist'},
                ],
              },
            },
          ),
        }),
        200,
      );
    });
    final PlaylistImportService service = PlaylistImportService(
      libraryRepository: libraryRepo,
      playlistRepository: playlistRepo,
      onlineMusic: _TimeoutOnlineProvider(),
      httpClientFactory: () => client,
    );

    final result = await service.fetchPublicSpotifyPlaylistTracks(
      'playlist123',
    );

    expect(result.title, 'Long Spotify List');
    expect(result.queries, hasLength(125));
    expect(result.queries.first, 'Spotify Song 1 Artist');
    expect(result.queries.last, 'Spotify Song 125 Artist');

    final PlaylistImportService importService = PlaylistImportService(
      libraryRepository: libraryRepo,
      playlistRepository: playlistRepo,
      onlineMusic: _UniqueImportOnlineProvider(),
    );
    final CloudAccount account = await libraryRepo.connectAccount(
      CloudProviderType.googleDrive,
    );
    final BatchPlaylistImportResult imported = await importService
        .importFromInput(
          cloudAccountId: account.id,
          cloudType: account.cloudType,
          customPlaylistName: '125 Song Batch',
          rawInput: List<String>.generate(
            125,
            (int i) => 'Unique Song ${i + 1} - Test Artist',
          ).join('\n'),
        );
    expect(imported.importedCount, 125);
    final PlaylistDetail? importedDetail = await playlistRepo.getPlaylistDetail(
      imported.playlist.id,
    );
    expect(importedDetail?.tracks, hasLength(125));
    expect(
      importedDetail!.tracks.every((Track track) => !track.inLibrary),
      isTrue,
    );
    client.close();
  });

  test('YtMusicProvider, DeezerMusicProvider & MusicBrainzProvider parse catalogs, spell fixes & skip short clips', () async {
    final Map<String, dynamic> ytmPayload = <String, dynamic>{
      'contents': <String, dynamic>{
        'tabbedSearchResultsRenderer': <String, dynamic>{
          'tabs': <dynamic>[
            <String, dynamic>{
              'tabRenderer': <String, dynamic>{
                'content': <String, dynamic>{
                  'sectionListRenderer': <String, dynamic>{
                    'contents': <dynamic>[
                      <String, dynamic>{
                        'itemSectionRenderer': <String, dynamic>{
                          'contents': <dynamic>[
                            <String, dynamic>{
                              'didYouMeanRenderer': <String, dynamic>{
                                'correctedQuery': <String, dynamic>{
                                  'runs': <dynamic>[
                                    <String, dynamic>{
                                      'text': 'Blinding Lights',
                                    },
                                  ],
                                },
                              },
                            },
                            <String, dynamic>{
                              'musicResponsiveListItemRenderer': <String, dynamic>{
                                'playlistItemData': <String, dynamic>{
                                  'videoId': 'ytm-blinding',
                                },
                                'thumbnail': <String, dynamic>{
                                  'musicThumbnailRenderer': <String, dynamic>{
                                    'thumbnail': <String, dynamic>{
                                      'thumbnails': <dynamic>[
                                        <String, dynamic>{
                                          'url': 'https://lh3.googleusercontent.com/art=w120-h120',
                                        },
                                      ],
                                    },
                                  },
                                },
                                'flexColumns': <dynamic>[
                                  <String, dynamic>{
                                    'musicResponsiveListItemFlexColumnRenderer':
                                        <String, dynamic>{
                                          'text': <String, dynamic>{
                                            'runs': <dynamic>[
                                              <String, dynamic>{
                                                'text': 'Blinding Lights',
                                              },
                                            ],
                                          },
                                        },
                                  },
                                  <String, dynamic>{
                                    'musicResponsiveListItemFlexColumnRenderer':
                                        <String, dynamic>{
                                          'text': <String, dynamic>{
                                            'runs': <dynamic>[
                                              <String, dynamic>{'text': 'Song'},
                                              <String, dynamic>{'text': ' • '},
                                              <String, dynamic>{
                                                'text': 'The Weeknd',
                                                'navigationEndpoint':
                                                    <String, dynamic>{
                                                      'browseEndpoint':
                                                          <String, dynamic>{
                                                            'browseId':
                                                                'UCweeknd',
                                                          },
                                                    },
                                              },
                                              <String, dynamic>{'text': ' • '},
                                              <String, dynamic>{'text': '3:20'},
                                            ],
                                          },
                                        },
                                  },
                                ],
                              },
                            },
                          ],
                        },
                      },
                    ],
                  },
                },
              },
            },
          ],
        },
      },
    };

    final ytmParsed = YtMusicProvider.parseSearchPayload(ytmPayload);
    expect(ytmParsed.correctedQuery, 'Blinding Lights');
    expect(ytmParsed.tracks.length, 1);
    expect(ytmParsed.tracks.single.remoteId, 'ytm-blinding');
    expect(ytmParsed.tracks.single.artist, 'The Weeknd');
    expect(ytmParsed.tracks.single.durationMs, 200000);
    expect(ytmParsed.tracks.single.artworkUrl, contains('=w544-h544-l90-rj'));

    final DeezerMusicProvider deezer = DeezerMusicProvider(
      httpClientFactory: () => MockClient((http.Request req) async {
        return http.Response(
          jsonEncode(<String, Object?>{
            'data': <Object?>[
              <String, Object?>{
                'id': 999,
                'title': 'Short Clip',
                'duration': 18,
                'rank': 1000,
              },
              <String, Object?>{
                'id': 12345,
                'title': 'Starboy',
                'duration': 230,
                'rank': 950000,
                'artist': <String, Object?>{'id': 4050, 'name': 'The Weeknd'},
                'album': <String, Object?>{
                  'id': 11,
                  'title': 'Starboy',
                  'cover_xl': 'http://cdn.deezer.com/starboy.jpg',
                },
              },
            ],
          }),
          200,
        );
      }),
    );
    final List<OnlineTrackResult> dzTracks = await deezer.searchSongs(
      'Starboy',
    );
    expect(dzTracks.length, 1);
    expect(dzTracks.single.title, 'Starboy');
    expect(dzTracks.single.artworkUrl, 'https://cdn.deezer.com/starboy.jpg');
    expect(
      dzTracks.single.encryptedMediaUrl,
      startsWith('deezer::Starboy::The Weeknd::230000::'),
    );

    final List<OnlineTrackResult> mbTracks =
        MusicBrainzProvider.parseRecordingsPayload(<String, dynamic>{
          'recordings': <dynamic>[
            <String, dynamic>{
              'id': 'mb-1',
              'title': 'After Hours',
              'length': 361000,
              'score': 98,
              'artist-credit': <dynamic>[
                <String, dynamic>{'name': 'The Weeknd'},
              ],
              'releases': <dynamic>[
                <String, dynamic>{'title': 'After Hours'},
              ],
            },
          ],
        });
    expect(mbTracks.length, 1);
    expect(mbTracks.single.album, 'After Hours');
  });

  test('AggregatedOnlineMusicProvider never emits raw TimeoutException on lag/offline and enforces Duration+Artist Audio Lock (±8s)', () async {
    final AggregatedOnlineMusicProvider offlineAgg =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: _TimeoutOnlineProvider(shouldThrowTimeout: true),
          youTubeProvider: _FakeYouTubeOnline(shouldFail: true),
          providerTimeout: const Duration(milliseconds: 80),
        );

    final List<OnlineSearchPage> pages = await offlineAgg
        .searchSongsProgressive('Midnight City')
        .toList();
    expect(pages, isNotEmpty);
    expect(pages.last.items, isEmpty);
    expect(pages.last.serversUnreachable, isTrue);

    final AggregatedOnlineMusicProvider oneCatalogOnline =
        AggregatedOnlineMusicProvider(
          jioSaavnProvider: _TimeoutOnlineProvider(
            items: const <OnlineTrackResult>[
              OnlineTrackResult(
                providerId: 'jiosaavn',
                remoteId: 'single-provider-hit',
                title: 'Midnight City',
                artist: 'M83',
                encryptedMediaUrl: 'jiosaavn::single-provider-hit',
              ),
            ],
          ),
          youTubeProvider: _FakeYouTubeOnline(shouldFail: true),
          providerTimeout: const Duration(milliseconds: 300),
        );
    final List<OnlineSearchPage> onlinePages = await oneCatalogOnline
        .searchSongsProgressive('Midnight City')
        .toList();
    expect(onlinePages.any((page) => page.items.isNotEmpty), isTrue);
    expect(onlinePages.last.serversUnreachable, isFalse);

    // Verify Duration + Artist Audio Lock (±8s) rejects mismatched lengths/covers
    const OnlineTrackResult target = OnlineTrackResult(
      providerId: OnlineSourceProviders.deezer,
      remoteId: 'dz-1',
      title: 'Starboy',
      artist: 'The Weeknd',
      durationMs: 230000,
      encryptedMediaUrl: '',
    );
    const OnlineTrackResult mismatchedCover = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'js-bad',
      title: 'Starboy',
      artist: 'Random Cover Singer',
      durationMs: 230000,
      encryptedMediaUrl: 'enc-bad',
    );
    const OnlineTrackResult mismatchedDuration = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'js-slowed',
      title: 'Starboy (Slowed)',
      artist: 'The Weeknd',
      durationMs: 270000,
      encryptedMediaUrl: 'enc-slowed',
    );
    const OnlineTrackResult exactStudio = OnlineTrackResult(
      providerId: OnlineSourceProviders.jiosaavn,
      remoteId: 'js-exact',
      title: 'Starboy',
      artist: 'The Weeknd, Daft Punk',
      durationMs: 232000,
      encryptedMediaUrl: 'enc-exact',
    );

    expect(
      StrictQueryRelevanceFilter.matchesAudioLock(
        target: target,
        candidate: mismatchedCover,
      ),
      isFalse,
    );
    expect(
      StrictQueryRelevanceFilter.matchesAudioLock(
        target: target,
        candidate: mismatchedDuration,
      ),
      isFalse,
    );
    expect(
      StrictQueryRelevanceFilter.matchesAudioLock(
        target: target,
        candidate: exactStudio,
      ),
      isTrue,
    );
  });

  test('Drift v9: Smart Shuffle, Multiple Independent Queues, PlaylistImport (inLibrary=false), Hidden/Snooze & play counts', () async {
    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final _TimeoutOnlineProvider stubOnline = _TimeoutOnlineProvider(
      items: const <OnlineTrackResult>[
        OnlineTrackResult(
          providerId: OnlineSourceProviders.jiosaavn,
          remoteId: 'imp-1',
          title: 'Levitating',
          artist: 'Dua Lipa',
          durationMs: 203000,
          encryptedMediaUrl: 'enc-levitating',
        ),
      ],
    );

    final LibraryRepository libraryRepo = LibraryRepository(
      database: db,
      registry: CloudProviderRegistry(<CloudStorageProvider>[
        _StubCloudProvider(),
      ]),
      onlineMusic: stubOnline,
    );
    final PlaylistRepository playlistRepo = PlaylistRepository(
      database: db,
      registry: CloudProviderRegistry(<CloudStorageProvider>[
        _StubCloudProvider(),
      ]),
    );
    final PlaybackStateRepository playbackRepo = PlaybackStateRepository(db);

    final CloudAccount account = await libraryRepo.connectAccount(
      CloudProviderType.googleDrive,
    );

    // 1-Tap Playlist Import keeps inLibrary == false
    final PlaylistImportService importService = PlaylistImportService(
      libraryRepository: libraryRepo,
      playlistRepository: playlistRepo,
      onlineMusic: stubOnline,
    );
    final BatchPlaylistImportResult imported = await importService
        .importFromInput(
          cloudAccountId: account.id,
          cloudType: account.cloudType,
          customPlaylistName: 'Imported Workout',
          rawInput: '1. Levitating - Dua Lipa',
        );
    expect(imported.importedCount, 1);
    final List<Track> libraryOnly = await libraryRepo.getTracksForAccount(
      account.id,
    );
    expect(libraryOnly, isEmpty);

    final Track importedTrack = (await libraryRepo.getAllAccountTracks(
      account.id,
    )).single;

    // Hide in Playlist & Playlist Sort Mode & Lyrics Offset
    await playlistRepo.hideTrackInPlaylist(
      playlistId: imported.playlist.id,
      trackId: importedTrack.id,
    );
    PlaylistDetail? detail = await playlistRepo.getPlaylistDetail(
      imported.playlist.id,
    );
    expect(detail?.tracks, isEmpty);
    expect(detail?.hiddenTracks.length, 1);

    await playlistRepo.unhideTrackInPlaylist(
      playlistId: imported.playlist.id,
      trackId: importedTrack.id,
    );
    await playlistRepo.setPlaylistSortMode(
      playlistId: imported.playlist.id,
      sortMode: PlaylistSortModes.title,
    );
    detail = await playlistRepo.getPlaylistDetail(imported.playlist.id);
    expect(detail?.tracks.length, 1);
    expect(detail?.playlist.sortMode, PlaylistSortModes.title);

    await libraryRepo.updateLyricsOffsetMs(importedTrack.id, -500);
    expect(
      (await libraryRepo.getTrackById(importedTrack.id))?.lyricsOffsetMs,
      -500,
    );

    // Snooze Track 30 Days
    await libraryRepo.snoozeTrack(importedTrack.id);
    final Track? snoozed = await libraryRepo.getTrackById(importedTrack.id);
    expect(LibraryRepository.isTrackSnoozed(snoozed!), isTrue);
    await libraryRepo.unsnoozeTrack(importedTrack.id);
    expect(
      LibraryRepository.isTrackSnoozed(
        (await libraryRepo.getTrackById(importedTrack.id))!,
      ),
      isFalse,
    );

    await libraryRepo.recordTrackPlayed(importedTrack.id);
    expect((await libraryRepo.getTrackById(importedTrack.id))?.playCount, 1);

    // Multiple Independent Queues
    final PlayableTrack pTrack = PlayableTrack.fromTrack(importedTrack);
    await playbackRepo.saveNamedQueue(
      name: 'Gym Queue',
      state: PersistedPlaybackState(
        queue: <PlayableTrack>[pTrack],
        currentIndex: 0,
        positionMs: 42000,
        shuffleEnabled: true,
      ),
    );
    final List<SavedQueue> queues = await playbackRepo.watchSavedQueues().first;
    expect(queues.single.name, 'Gym Queue');
    expect(playbackRepo.decodeSavedQueue(queues.single)?.positionMs, 42000);

    // Fewer Repeats Smart Shuffle spacing check
    final QueueManager qm = QueueManager(random: Random(42));
    final List<PlayableTrack> batch = <PlayableTrack>[
      pTrack,
      PlayableTrack(
        trackId: 2,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r2',
        title: 'Song 2',
        artist: 'Artist B',
      ),
      PlayableTrack(
        trackId: 3,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'r3',
        title: 'Song 3',
        artist: 'Artist C',
      ),
    ];
    qm.playNow(batch, startIndex: 0);
    qm.recordPlayedForShuffle(pTrack);
    qm.setShuffleEnabled(true);
    expect(qm.tracks.first.remoteFileId, pTrack.remoteFileId);
  });

  testWidgets(
    '360x640 UI check: Search chips + spell-fix without TimeoutException, and NowPlaying keeps removed controls absent',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
        await db.close();
      });

      final _TimeoutOnlineProvider slowOnline = _TimeoutOnlineProvider(
        shouldThrowTimeout: true,
      );
      final LibraryRepository libraryRepo = LibraryRepository(
        database: db,
        registry: CloudProviderRegistry(<CloudStorageProvider>[
          _StubCloudProvider(),
        ]),
        onlineMusic: slowOnline,
      );
      final CloudAccount account = await libraryRepo.connectAccount(
        CloudProviderType.googleDrive,
      );

      final _TestAudioPlayer testPlayer = _TestAudioPlayer();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: _EmptyStreamResolver(),
        playerAdapter: testPlayer,
      );
      addTearDown(handler.dispose);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('search_scope'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioFilePickerProvider.overrideWithValue(_NoopPicker()),
            onlineMusicProvider.overrideWithValue(
              AggregatedOnlineMusicProvider(
                jioSaavnProvider: slowOnline,
                youTubeProvider: _FakeYouTubeOnline(shouldFail: true),
                providerTimeout: const Duration(milliseconds: 50),
              ),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: MaterialApp(
            home: Scaffold(body: SearchScreen(account: account)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.enterText(find.byType(TextField), 'midnight');
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('TimeoutException'), findsNothing);
      expect(find.text("Couldn't reach music servers — Retry"), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('Artists'), findsOneWidget);
      expect(find.text('Albums'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Verify NowPlayingScreen keeps removed controls absent
      await handler.playTracks(const <PlayableTrack>[
        PlayableTrack(
          trackId: 1,
          cloudType: CloudProviderType.googleDrive,
          remoteFileId: 'np-1',
          title: 'Starlight',
          artist: 'Muse',
          durationMs: 240000,
        ),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey<String>('now_playing_scope'),
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureStorageServiceProvider.overrideWithValue(_MemSecureStorage()),
            audioFilePickerProvider.overrideWithValue(_NoopPicker()),
            onlineMusicProvider.overrideWithValue(
              AggregatedOnlineMusicProvider(
                jioSaavnProvider: slowOnline,
                youTubeProvider: _FakeYouTubeOnline(shouldFail: true),
                providerTimeout: const Duration(milliseconds: 50),
              ),
            ),
            audioHandlerProvider.overrideWithValue(handler),
          ],
          child: const MaterialApp(home: NowPlayingScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Starlight'), findsOneWidget);
      expect(find.text('A–B Loop'), findsNothing);
      expect(find.text('Vibe Tuner'), findsNothing);
      expect(find.text('Equalizer'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
