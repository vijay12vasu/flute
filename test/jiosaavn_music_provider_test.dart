import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flute/online_music/jiosaavn/des_ecb.dart';
import 'package:flute/online_music/jiosaavn/html_entity_decoder.dart';
import 'package:flute/online_music/jiosaavn/jiosaavn_music_provider.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/stream_links/stream_link_models.dart';

String _encryptForJioSaavnTest(String plainUrl, {String key = '38346591'}) {
  final DesEcbCodec codec = DesEcbCodec(Uint8List.fromList(utf8.encode(key)));
  final Uint8List cipher = codec.encryptBytes(
    Uint8List.fromList(utf8.encode(plainUrl)),
  );
  return base64Encode(cipher);
}

void main() {
  test('DesEcbCodec matches standard FIPS 46-3 block test vector', () {
    final DesEcbCodec codec = DesEcbCodec(
      Uint8List.fromList(<int>[0x13, 0x34, 0x57, 0x79, 0x9B, 0xBC, 0xDF, 0xF1]),
    );
    const int plaintextBlock = 0x0123456789ABCDEF;
    const int expectedCipherBlock = 0x85E813540F0AB405;

    final int actualCipher = codec.processBlock(plaintextBlock, encrypt: true);
    expect(actualCipher, expectedCipherBlock);

    final int roundTripPlain = codec.processBlock(actualCipher, encrypt: false);
    expect(roundTripPlain, plaintextBlock);
  });

  test('decodeHtmlEntities decodes named and numeric entities cleanly', () {
    expect(
      decodeHtmlEntities('Midnight &amp; &quot;Neon&quot; &#039;Dream&#x27;'),
      'Midnight & "Neon" \'Dream\'',
    );
    expect(
      decodeHtmlEntities('Track &amp;amp; Echoes&nbsp;&nbsp;'),
      'Track & Echoes',
    );
  });

  test('JioSaavnMusicProvider searchSongs queries v4 API, supports dual shapes, extracts artist/album, and ignores 30s preview URLs', () async {
    const String v4Url = 'http://aac.saavncdn.com/420/aurora_96.mp4';
    const String legacyUrl = 'http://aac.saavncdn.com/421/legacy_96.mp4';
    final String v4Encrypted = _encryptForJioSaavnTest(v4Url);
    final String legacyEncrypted = _encryptForJioSaavnTest(legacyUrl);

    Uri? songRequestUri;
    final MockClient mockHttp = MockClient((http.Request request) async {
      final String call = request.url.queryParameters['__call'] ?? '';
      if (call == 'search.getAlbumResults') {
        return http.Response(
          jsonEncode(<String, Object?>{'results': <Object>[]}),
          200,
        );
      }
      songRequestUri = request.url;
      return http.Response(
        jsonEncode(<String, Object?>{
          'total': 45,
          'results': <Map<String, Object?>>[
            // v4 nested shape (`more_info`) with artwork + artistMap
            <String, Object?>{
              'id': 'song-42',
              'type': 'song',
              'title': 'Neon &amp; &quot;Skyline&quot; &#039;26',
              'image': 'http://c.saavncdn.com/420/aurora-150x150.jpg',
              'more_info': <String, Object?>{
                'encrypted_media_url': v4Encrypted,
                'media_preview_url':
                    'https://preview.saavncdn.com/420/aurora_96_preview.mp4',
                'duration': '245',
                '320kbps': 'true',
                'album': 'Midnight &amp; OST',
                'artistMap': <String, Object?>{
                  'primary_artists': <Map<String, Object?>>[
                    <String, Object?>{'name': 'Aria Vox'},
                    <String, Object?>{'name': 'Synth &amp; Co'},
                  ],
                },
              },
            },
            // Artistless real song should appear AFTER artist-bearing songs
            <String, Object?>{
              'id': 'song-no-artist',
              'title': 'Instrumental Reprise',
              'encrypted_media_url': legacyEncrypted,
              'duration': '120',
            },
            // Legacy top-level shape
            <String, Object?>{
              'id': 'song-43',
              'song': 'Retro Signal',
              'encrypted_media_url': legacyEncrypted,
              'image': 'https://c.saavncdn.com/421/retro-50x50.jpg',
              'duration': 180,
              '320kbps': false,
              'album': 'Retro Vibes',
              'primary_artists': 'DJ Horizon',
            },
            // Non-song item (podcast/episode) MUST be rejected
            <String, Object?>{
              'id': 'podcast-1',
              'type': 'episode',
              'title': 'Music Talk Ep 1',
              'encrypted_media_url': legacyEncrypted,
              'duration': '900',
            },
            // Short < 30s clip MUST be rejected
            <String, Object?>{
              'id': 'clip-short',
              'type': 'song',
              'title': 'Quick Teaser',
              'encrypted_media_url': legacyEncrypted,
              'duration': '22',
            },
            // Preview-only item must still be ignored
            <String, Object?>{
              'id': 'preview-only-ignored',
              'title': 'Preview Only Track',
              'more_info': <String, Object?>{
                'media_preview_url':
                    'https://preview.saavncdn.com/000/clip_96_preview.mp4',
              },
            },
          ],
        }),
        200,
      );
    });

    final JioSaavnMusicProvider provider = JioSaavnMusicProvider(
      httpClientFactory: () => mockHttp,
    );

    final OnlineSearchPage pageResult = await provider.searchSongs(
      'neon skyline',
      page: 1,
      limit: 30,
    );

    expect(songRequestUri?.host, 'www.jiosaavn.com');
    expect(songRequestUri?.queryParameters['__call'], 'search.getResults');
    expect(songRequestUri?.queryParameters['api_version'], '4');
    expect(songRequestUri?.queryParameters['ctx'], 'web6dot0');
    expect(songRequestUri?.queryParameters['q'], 'neon skyline');
    expect(songRequestUri?.queryParameters['n'], '30');

    expect(pageResult.page, 1);
    expect(pageResult.total, 45);
    expect(pageResult.hasMore, isTrue);
    expect(pageResult.items, hasLength(3));

    expect(pageResult.items[0].remoteId, 'song-42');
    expect(pageResult.items[0].title, 'Neon & "Skyline" \'26');
    expect(pageResult.items[0].artist, 'Aria Vox, Synth & Co');
    expect(pageResult.items[0].album, 'Midnight & OST');
    expect(
      pageResult.items[0].artworkUrl,
      'https://c.saavncdn.com/420/aurora-500x500.jpg',
    );
    expect(pageResult.items[0].durationMs, 245000);
    expect(pageResult.items[0].supports320kbps, isTrue);

    expect(pageResult.items[1].remoteId, 'song-43');
    expect(pageResult.items[1].title, 'Retro Signal');
    expect(pageResult.items[1].artist, 'DJ Horizon');
    expect(pageResult.items[1].album, 'Retro Vibes');
    expect(
      pageResult.items[1].artworkUrl,
      'https://c.saavncdn.com/421/retro-500x500.jpg',
    );
    expect(pageResult.items[1].durationMs, 180000);

    // Artistless track is kept but sorted behind artist-bearing hits
    expect(pageResult.items[2].remoteId, 'song-no-artist');
  });

  test('JioSaavnMusicProvider falls back to non-v4 search, merges/deduplicates movie album tracks on page 1, and paginates page 2', () async {
    final String song1Enc = _encryptForJioSaavnTest(
      'https://aac.saavncdn.com/1/s1_96.mp4',
    );
    final String song2Enc = _encryptForJioSaavnTest(
      'https://aac.saavncdn.com/2/s2_96.mp4',
    );
    final String song3Enc = _encryptForJioSaavnTest(
      'https://aac.saavncdn.com/3/s3_96.mp4',
    );

    final List<String> calls = <String>[];
    final MockClient mockHttp = MockClient((http.Request request) async {
      final String call = request.url.queryParameters['__call'] ?? '';
      final String page = request.url.queryParameters['p'] ?? '';
      final String apiVersion =
          request.url.queryParameters['api_version'] ?? '';
      calls.add('$call:p$page:v$apiVersion');

      if (call == 'search.getResults' && page == '1') {
        if (apiVersion == '4') {
          // Force v4 empty -> triggers fallback to legacy endpoint
          return http.Response(
            jsonEncode(<String, Object?>{'total': 0, 'results': <Object>[]}),
            200,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'total': 3,
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'track-1',
                'title': 'Movie Theme',
                'encrypted_media_url': song1Enc,
                'duration': '210',
                'album': 'Blockbuster Movie',
                'music': 'Composer One',
              },
            ],
          }),
          200,
        );
      }

      if (call == 'search.getAlbumResults') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'results': <Map<String, Object?>>[
              <String, Object?>{'id': 'alb-99', 'title': 'Blockbuster Movie'},
            ],
          }),
          200,
        );
      }

      if (call == 'content.getAlbumDetails') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'id': 'alb-99',
            'title': 'Blockbuster Movie',
            'list': <Map<String, Object?>>[
              // Duplicate track-1 must be deduplicated cleanly
              <String, Object?>{
                'id': 'track-1',
                'title': 'Movie Theme',
                'more_info': <String, Object?>{
                  'encrypted_media_url': song1Enc,
                  'duration': '210',
                },
              },
              // Unique soundtrack track discovered via movie expansion
              <String, Object?>{
                'id': 'track-2',
                'title': 'Credits Ballad',
                'more_info': <String, Object?>{
                  'encrypted_media_url': song2Enc,
                  'duration': '195',
                  'singers': 'Vocal Star',
                },
              },
            ],
          }),
          200,
        );
      }

      if (call == 'search.getResults' && page == '2') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'total': 32,
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'track-3',
                'title': 'Bonus Track',
                'more_info': <String, Object?>{
                  'encrypted_media_url': song3Enc,
                  'duration': '160',
                },
              },
            ],
          }),
          200,
        );
      }

      return http.Response('{}', 404);
    });

    final JioSaavnMusicProvider provider = JioSaavnMusicProvider(
      httpClientFactory: () => mockHttp,
    );

    final OnlineSearchPage page1 = await provider.searchSongs(
      'blockbuster movie',
      page: 1,
      limit: 30,
    );
    expect(calls, contains('search.getResults:p1:v4'));
    expect(calls, contains('search.getResults:p1:v'));
    expect(calls, contains('search.getAlbumResults:p1:v4'));
    expect(calls, contains('content.getAlbumDetails:p:v4'));
    expect(
      page1.items.map((OnlineTrackResult t) => t.remoteId).toList(),
      <String>['track-1', 'track-2'],
    );
    expect(page1.items[1].album, 'Blockbuster Movie');
    expect(page1.items[1].artist, 'Vocal Star');
    expect(page1.hasMore, isFalse);

    calls.clear();
    final OnlineSearchPage page2 = await provider.searchSongs(
      'blockbuster movie',
      page: 2,
      limit: 30,
    );
    // Page 2 skips movie expansion and evaluates hasMore=false since 32 <= 2*30
    expect(calls, <String>['search.getResults:p2:v4']);
    expect(page2.items.single.remoteId, 'track-3');
    expect(page2.page, 2);
    expect(page2.hasMore, isFalse);
  });

  test('JioSaavnMusicProvider decrypts DES-ECB URL and maps AudioQualityMode with fallbacks', () async {
    const String rawDecrypted = 'http://aac.saavncdn.com/777/midnight_96.mp4';
    final String encrypted = _encryptForJioSaavnTest(rawDecrypted);

    expect(decryptJioSaavnMediaUrl(encrypted), rawDecrypted);

    final JioSaavnMusicProvider directProvider = JioSaavnMusicProvider();
    expect(
      (await directProvider.resolveAudioStream(
        encrypted,
        AudioQualityMode.lowData,
      )).toString(),
      'https://aac.saavncdn.com/777/midnight_48.mp4',
    );
    expect(
      (await directProvider.resolveAudioStream(
        encrypted,
        AudioQualityMode.balanced,
      )).toString(),
      'https://aac.saavncdn.com/777/midnight_96.mp4',
    );
    expect(
      (await directProvider.resolveAudioStream(
        encrypted,
        AudioQualityMode.high,
      )).toString(),
      'https://aac.saavncdn.com/777/midnight_320.mp4',
    );

    final JioSaavnMusicProvider fallbackProvider = JioSaavnMusicProvider(
      urlReachableCheck: (Uri uri) async {
        final String path = uri.path;
        return !path.endsWith('_48.mp4') && !path.endsWith('_320.mp4');
      },
    );
    expect(
      (await fallbackProvider.resolveAudioStream(
        encrypted,
        AudioQualityMode.lowData,
      )).toString(),
      'https://aac.saavncdn.com/777/midnight_96.mp4',
    );
    expect(
      (await fallbackProvider.resolveAudioStream(
        encrypted,
        AudioQualityMode.high,
      )).toString(),
      'https://aac.saavncdn.com/777/midnight_160.mp4',
    );
  });

  test('JioSaavnMusicProvider rejects 30s preview URLs and surfaces clean network errors', () async {
    final String previewEncrypted = _encryptForJioSaavnTest(
      'https://preview.saavncdn.com/999/clip_96_preview.mp4',
    );
    final JioSaavnMusicProvider provider = JioSaavnMusicProvider(
      httpClientFactory: () => MockClient((_) async {
        throw const SocketException('Offline');
      }),
    );

    await expectLater(
      () => provider.resolveAudioStream(
        previewEncrypted,
        AudioQualityMode.balanced,
      ),
      throwsA(
        isA<OnlineMusicException>().having(
          (OnlineMusicException e) => e.code,
          'code',
          'jiosaavn_preview_rejected',
        ),
      ),
    );

    await expectLater(
      () => provider.searchSongs('midnight'),
      throwsA(
        isA<OnlineMusicException>().having(
          (OnlineMusicException e) => e.isNetworkError,
          'isNetworkError',
          isTrue,
        ),
      ),
    );
  });

  test('JioSaavnMusicProvider resolveAudioCandidates steps down bitrates and caches search results in RAM with TTL + clearCache', () async {
    const String url = 'http://aac.saavncdn.com/555/neon_96.mp4';
    final String encrypted = _encryptForJioSaavnTest(url);

    int networkSearchCalls = 0;
    DateTime fakeClock = DateTime(2026, 12, 9, 12, 0);

    final JioSaavnMusicProvider provider = JioSaavnMusicProvider(
      searchCacheTtl: const Duration(minutes: 10),
      nowProvider: () => fakeClock,
      httpClientFactory: () => MockClient((http.Request request) async {
        final String call = request.url.queryParameters['__call'] ?? '';
        if (call == 'search.getAlbumResults') {
          return http.Response(
            jsonEncode(<String, Object?>{'results': <Object>[]}),
            200,
          );
        }
        networkSearchCalls += 1;
        return http.Response(
          jsonEncode(<String, Object?>{
            'total': 1,
            'results': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'cache-track-1',
                'type': 'song',
                'title': 'RAM Cached Track',
                'more_info': <String, Object?>{
                  'encrypted_media_url': encrypted,
                  'duration': '210',
                  'singers': 'Aria Vox',
                },
              },
            ],
          }),
          200,
        );
      }),
    );

    // Ordered bitrate candidates for self-healing step-down
    final List<Uri> highCandidates = await provider.resolveAudioCandidates(
      encrypted,
      AudioQualityMode.high,
    );
    expect(
      highCandidates.map((Uri u) => u.path.split('/').last).toList(),
      <String>['neon_320.mp4', 'neon_160.mp4', 'neon_96.mp4', 'neon_48.mp4'],
    );
    final List<Uri> balancedCandidates = await provider.resolveAudioCandidates(
      encrypted,
      AudioQualityMode.balanced,
    );
    expect(
      balancedCandidates.map((Uri u) => u.path.split('/').last).toList(),
      <String>['neon_96.mp4', 'neon_48.mp4'],
    );

    // Search hits network once, then serves from RAM within 10-minute TTL
    final OnlineSearchPage firstHit = await provider.searchSongs('Neon Cache');
    final OnlineSearchPage secondHit = await provider.searchSongs(
      '  neon cache  ',
    );
    expect(networkSearchCalls, 1);
    expect(secondHit.items.single.remoteId, firstHit.items.single.remoteId);

    // Advancing clock past 10m TTL expires RAM cache and refreshes cleanly
    fakeClock = fakeClock.add(const Duration(minutes: 11));
    await provider.searchSongs('neon cache');
    expect(networkSearchCalls, 2);

    // clearCache wipes RAM cache immediately
    provider.clearCache();
    await provider.searchSongs('neon cache');
    expect(networkSearchCalls, 3);
  });

  test(
    'JioSaavnMusicProvider parses play_count strings/ints into popularityRank',
    () async {
      final String encrypted = _encryptForJioSaavnTest(
        'https://aac.saavncdn.com/111/husn_96.mp4',
      );
      final JioSaavnMusicProvider provider = JioSaavnMusicProvider(
        httpClientFactory: () => MockClient((http.Request request) async {
          final String call = request.url.queryParameters['__call'] ?? '';
          if (call == 'search.getAlbumResults') {
            return http.Response(
              jsonEncode(<String, Object?>{'results': <Object>[]}),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'total': 2,
              'results': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'js-viral',
                  'type': 'song',
                  'title': 'Husn',
                  'play_count': '240,500,123',
                  'more_info': <String, Object?>{
                    'encrypted_media_url': encrypted,
                    'duration': '217',
                    'singers': 'Anuv Jain',
                  },
                },
                <String, Object?>{
                  'id': 'js-obscure',
                  'type': 'song',
                  'title': 'Husn',
                  'more_info': <String, Object?>{
                    'encrypted_media_url': encrypted,
                    'duration': '205',
                    'play_count': 42000,
                    'singers': 'Surjit Khan',
                  },
                },
              ],
            }),
            200,
          );
        }),
      );

      final OnlineSearchPage page = await provider.searchSongs('Husn');
      expect(page.items[0].popularityRank, 240500123);
      expect(page.items[1].popularityRank, 42000);
    },
  );
}
