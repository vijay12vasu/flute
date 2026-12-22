import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flute/stream_links/stream_link_models.dart';
import 'package:flute/stream_links/stream_link_resolver.dart';
import 'package:flute/stream_links/youtube/youtube_stream_resolver.dart';

class _FakeYouTubeGateway implements YouTubeClientGateway {
  final Map<String, ({String title, Duration? duration, bool isLive})> videos =
      <String, ({String title, Duration? duration, bool isLive})>{};
  final Map<String, Map<YouTubeClientProfile, List<YouTubeAudioCandidate>>>
  streamsByProfile =
      <String, Map<YouTubeClientProfile, List<YouTubeAudioCandidate>>>{};
  final Set<String> failingIds = <String>{};
  final List<YouTubeClientProfile> requestedProfiles = <YouTubeClientProfile>[];

  @override
  Future<({String title, Duration? duration, bool isLive})> getVideoInfo(
    String videoId,
  ) async {
    if (failingIds.contains(videoId) || !videos.containsKey(videoId)) {
      throw StateError('Video $videoId is unavailable');
    }
    return videos[videoId]!;
  }

  @override
  Future<List<YouTubeAudioCandidate>> getAudioOnlyStreams(
    String videoId, {
    YouTubeClientProfile clientProfile = YouTubeClientProfile.androidVr,
  }) async {
    requestedProfiles.add(clientProfile);
    if (failingIds.contains(videoId)) {
      throw StateError('Video $videoId is unavailable');
    }
    final Map<YouTubeClientProfile, List<YouTubeAudioCandidate>>? byProfile =
        streamsByProfile[videoId];
    if (byProfile == null || !byProfile.containsKey(clientProfile)) {
      throw StateError('No streams for client ${clientProfile.label}');
    }
    return byProfile[clientProfile]!;
  }
}

void main() {
  group('YouTubeStreamResolver URL parsing, client fallback, and byte stream', () {
    late _FakeYouTubeGateway gateway;
    late Map<String, YouTubeProbeResult> probeResultsByBaseUrl;
    late List<({Uri url, Map<String, String> headers})> probeCalls;
    late List<Uri> chunkRequests;
    late YouTubeStreamResolver resolver;
    late StreamLinkResolverRegistry registry;

    String baseUrlWithoutRange(Uri uri) {
      final Map<String, String> params = Map<String, String>.from(
        uri.queryParameters,
      )..remove('range');
      return Uri(
        scheme: uri.scheme,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        path: uri.path,
        queryParameters: params.isEmpty ? null : params,
      ).toString();
    }

    setUp(() {
      gateway = _FakeYouTubeGateway();
      probeResultsByBaseUrl = <String, YouTubeProbeResult>{};
      probeCalls = <({Uri url, Map<String, String> headers})>[];
      chunkRequests = <Uri>[];

      resolver = YouTubeStreamResolver(
        gateway: gateway,
        streamProbe: (Uri rangedUrl, Map<String, String> headers) async {
          probeCalls.add((url: rangedUrl, headers: headers));
          expect(rangedUrl.queryParameters['range'], '0-1023');
          return probeResultsByBaseUrl[baseUrlWithoutRange(rangedUrl)] ??
              const YouTubeProbeResult(
                statusCode: 206,
                bytesRead: 1024,
                totalLength: 4096,
              );
        },
        httpClientFactory: () => MockClient((http.Request request) async {
          chunkRequests.add(request.url);
          return http.Response.bytes(
            Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
            206,
          );
        }),
      );
      registry = StreamLinkResolverRegistry(<StreamLinkResolver>[resolver]);
    });

    test('supports youtu.be, watch, shorts, and music.youtube.com formats', () {
      const String id = 'dQw4w9WgXcQ';
      expect(
        YouTubeStreamResolver.extractVideoId(
          Uri.parse('https://youtu.be/$id?si=abc'),
        ),
        id,
      );
      expect(
        YouTubeStreamResolver.extractVideoId(
          Uri.parse('https://www.youtube.com/watch?v=$id&t=42'),
        ),
        id,
      );
      expect(
        YouTubeStreamResolver.extractVideoId(
          Uri.parse('https://youtube.com/shorts/$id?feature=share'),
        ),
        id,
      );
      expect(
        YouTubeStreamResolver.extractVideoId(
          Uri.parse('https://music.youtube.com/watch?v=$id&list=RD'),
        ),
        id,
      );
      expect(
        YouTubeStreamResolver.extractVideoId(
          Uri.parse('https://example.com/watch?v=$id'),
        ),
        isNull,
      );
      expect(
        () => registry.resolveForUrl('not a valid link'),
        throwsA(
          isA<StreamLinkException>().having(
            (StreamLinkException e) => e.code,
            'code',
            'invalid_url',
          ),
        ),
      );
      expect(
        () => registry.resolveForUrl('https://vimeo.com/123456'),
        throwsA(
          isA<StreamLinkException>().having(
            (StreamLinkException e) => e.code,
            'code',
            'unsupported_link',
          ),
        ),
      );
    });

    test('extracts metadata, prioritizes mp4a/MP4 audioOnly, and serves in-memory &range chunks', () async {
      const String id = 'abc123XYZ89';
      gateway.videos[id] = (
        title: '  Solaris Drift   (Mix) ',
        duration: const Duration(minutes: 3, seconds: 45),
        isLive: false,
      );
      gateway.streamsByProfile[id] =
          <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
            YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/muxed?clen=9000'),
                bitrateBitsPerSecond: 192000,
                containerName: 'mp4',
                mimeType: 'video/mp4',
                isMuxed: true,
                clientProfile: YouTubeClientProfile.androidVr,
              ),
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/webm_high?clen=5000'),
                bitrateBitsPerSecond: 160000,
                containerName: 'webm',
                mimeType: 'audio/webm',
                codec: 'opus',
                contentLength: 5000,
                clientProfile: YouTubeClientProfile.androidVr,
              ),
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/mp4_best?clen=4096'),
                bitrateBitsPerSecond: 128000,
                containerName: 'mp4',
                mimeType: 'audio/mp4',
                codec: 'mp4a.40.2',
                contentLength: 4096,
                clientProfile: YouTubeClientProfile.androidVr,
              ),
            ],
          };

      final StreamLinkMetadata meta = await resolver.fetchMetadata(
        Uri.parse('https://music.youtube.com/watch?v=$id'),
      );
      expect(meta.title, 'Solaris Drift (Mix)');
      expect(meta.durationMs, 225000);
      expect(meta.remoteId, 'yt:$id');

      final ResolvedAudioStream resolved = await resolver.resolveAudioStream(
        'https://youtube.com/shorts/$id',
      );
      expect(resolved.streamUri.toString(), contains('mp4_best'));
      expect(resolved.contentLength, 4096);
      expect(resolved.contentType, 'audio/mp4');
      expect(resolved.byteStreamFactory, isNotNull);
      expect(
        resolved.headers['User-Agent'],
        YouTubeClientProfile.androidVr.userAgent,
      );
      expect(resolved.headers.containsKey('Authorization'), isFalse);

      // Verify byteStreamFactory sends exact &range=start-end query params.
      final List<int> bytes = await resolved.byteStreamFactory!(0, 5)
          .expand((List<int> b) => b)
          .toList();
      expect(bytes, <int>[1, 2, 3, 4, 5]);
      expect(chunkRequests.single.queryParameters['range'], '0-4');
    });

    test(
      'falls through at most two fast clients and accepts a muxed fallback',
      () async {
        const String id = 'fallback123';
        gateway.streamsByProfile[id] =
            <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
              YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri.parse('https://audio.example/vr_audio_403'),
                  bitrateBitsPerSecond: 128000,
                  containerName: 'mp4',
                  codec: 'mp4a.40.2',
                  clientProfile: YouTubeClientProfile.androidVr,
                ),
              ],
              // The second fast candidate is sufficient; slower clients are skipped.
              YouTubeClientProfile.tv: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri.parse('https://audio.example/tv_muxed_ok?clen=8192'),
                  bitrateBitsPerSecond: 96000,
                  containerName: 'mp4',
                  isMuxed: true,
                  contentLength: 8192,
                  clientProfile: YouTubeClientProfile.tv,
                ),
              ],
            };

        probeResultsByBaseUrl['https://audio.example/vr_audio_403'] =
            const YouTubeProbeResult(statusCode: 403, bytesRead: 0);
        probeResultsByBaseUrl['https://audio.example/tv_muxed_ok'] =
            const YouTubeProbeResult(
              statusCode: 206,
              bytesRead: 1024,
              totalLength: 8192,
            );

        final ResolvedAudioStream resolved = await resolver.resolveAudioStream(
          'https://youtu.be/$id',
        );

        expect(
          resolved.streamUri.toString(),
          'https://audio.example/tv_muxed_ok?clen=8192',
        );
        expect(resolved.contentLength, 8192);
        expect(resolved.contentType, 'video/mp4');
        expect(
          resolved.headers['User-Agent'],
          YouTubeClientProfile.tv.userAgent,
        );
        expect(gateway.requestedProfiles, <YouTubeClientProfile>[
          YouTubeClientProfile.androidVr,
          YouTubeClientProfile.tv,
        ]);
        expect(probeCalls.length, 2);
      },
    );

    test(
      'all clients blocked with HTTP 403 does not mark video unavailable',
      () async {
        const String id = 'blocked1234';
        gateway.streamsByProfile[id] =
            <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
              YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri.parse('https://audio.example/blocked'),
                  bitrateBitsPerSecond: 128000,
                  containerName: 'mp4',
                  clientProfile: YouTubeClientProfile.androidVr,
                ),
              ],
            };
        probeResultsByBaseUrl['https://audio.example/blocked'] =
            const YouTubeProbeResult(statusCode: 403, bytesRead: 0);

        await expectLater(
          () => resolver.resolveAudioStream('https://youtu.be/$id'),
          throwsA(
            isA<StreamLinkException>()
                .having(
                  (StreamLinkException e) => e.code,
                  'code',
                  'youtube_stream_blocked',
                )
                .having(
                  (StreamLinkException e) => e.isUnavailable,
                  'isUnavailable',
                  isFalse,
                ),
          ),
        );
        final int firstAttemptCount = gateway.requestedProfiles.length;
        expect(resolver.isVideoNegativeCached(id), isTrue);

        await expectLater(
          () => resolver.resolveAudioStream('https://youtu.be/$id'),
          throwsA(
            isA<StreamLinkException>().having(
              (StreamLinkException e) => e.code,
              'code',
              'youtube_negative_cache',
            ),
          ),
        );
        expect(gateway.requestedProfiles.length, firstAttemptCount);
      },
    );

    test(
      'marks genuinely missing/unavailable videos as isUnavailable',
      () async {
        const String id = 'deadbeef123';
        gateway.failingIds.add(id);

        await expectLater(
          () => resolver.fetchMetadata(Uri.parse('https://youtu.be/$id')),
          throwsA(
            isA<StreamLinkException>().having(
              (StreamLinkException e) => e.isUnavailable,
              'isUnavailable',
              isTrue,
            ),
          ),
        );
      },
    );

    test('selects bitrate according to AudioQualityMode (Low Data, Balanced, High)', () async {
      const String id = 'qual1234567';
      gateway.streamsByProfile[id] =
          <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
            YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/opus_52k?clen=1000'),
                bitrateBitsPerSecond: 52000,
                containerName: 'webm',
                codec: 'opus',
                contentLength: 1000,
              ),
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/aac_128k?clen=2000'),
                bitrateBitsPerSecond: 128000,
                containerName: 'mp4',
                codec: 'mp4a.40.2',
                contentLength: 2000,
              ),
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/aac_256k?clen=4000'),
                bitrateBitsPerSecond: 256000,
                containerName: 'mp4',
                codec: 'mp4a.40.2',
                contentLength: 4000,
              ),
            ],
          };

      final ResolvedAudioStream lowStream = await resolver.resolveAudioStream(
        'https://youtu.be/$id',
        quality: AudioQualityMode.lowData,
      );
      expect(lowStream.streamUri.toString(), contains('opus_52k'));

      final ResolvedAudioStream balancedStream = await resolver
          .resolveAudioStream(
            'https://youtu.be/$id',
            quality: AudioQualityMode.balanced,
          );
      expect(balancedStream.streamUri.toString(), contains('aac_128k'));

      final ResolvedAudioStream highStream = await resolver.resolveAudioStream(
        'https://youtu.be/$id',
        quality: AudioQualityMode.high,
      );
      expect(highStream.streamUri.toString(), contains('aac_256k'));
    });

    test('caches resolved streams in RAM for 45 min, respects forceRefresh/TTL, and chunks at 128 KB', () async {
      expect(YouTubeStreamResolver.defaultChunkSizeBytes, 128 * 1024);

      DateTime clock = DateTime.utc(2026, 12, 9, 10, 0, 0);
      final YouTubeStreamResolver cachedResolver = YouTubeStreamResolver(
        gateway: gateway,
        cacheTtl: const Duration(minutes: 30),
        nowProvider: () => clock,
        streamProbe: (Uri rangedUrl, Map<String, String> headers) async {
          probeCalls.add((url: rangedUrl, headers: headers));
          return const YouTubeProbeResult(
            statusCode: 206,
            bytesRead: 1024,
            totalLength: 450000,
          );
        },
        httpClientFactory: () => MockClient((http.Request request) async {
          chunkRequests.add(request.url);
          return http.Response.bytes(Uint8List.fromList(<int>[1, 2, 3]), 206);
        }),
      );

      const String id = 'cache123456';
      gateway.streamsByProfile[id] =
          <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
            YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
              YouTubeAudioCandidate(
                url: Uri.parse('https://audio.example/cached?clen=450000'),
                bitrateBitsPerSecond: 128000,
                containerName: 'mp4',
                codec: 'mp4a.40.2',
                contentLength: 450000,
              ),
            ],
          };

      // First resolve probes once.
      final ResolvedAudioStream s1 = await cachedResolver.resolveAudioStream(
        'https://youtu.be/$id',
      );
      expect(probeCalls.length, 1);

      // Chunking splits > 128 KB range cleanly starting at 0-131071.
      await s1.byteStreamFactory!(0, 250000).drain<void>();
      expect(chunkRequests.first.queryParameters['range'], '0-131071');

      // Within 30 minutes: hits RAM cache without re-querying gateway or probe.
      clock = clock.add(const Duration(minutes: 20));
      await cachedResolver.resolveAudioStream('https://youtu.be/$id');
      expect(probeCalls.length, 1);

      // forceRefresh: true bypasses RAM cache cleanly.
      await cachedResolver.resolveAudioStream(
        'https://youtu.be/$id',
        forceRefresh: true,
      );
      expect(probeCalls.length, 2);

      // After 30-min TTL expires: re-probes cleanly.
      clock = clock.add(const Duration(minutes: 31));
      await cachedResolver.resolveAudioStream('https://youtu.be/$id');
      expect(probeCalls.length, 3);
    });

    test(
      'skips empty/hostless URIs and continues past androidVr/tv to ios/android fallback clients',
      () async {
        const String id = 'iosFallbk01';
        gateway.streamsByProfile[id] =
            <YouTubeClientProfile, List<YouTubeAudioCandidate>>{
              YouTubeClientProfile.androidVr: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri(), // empty hostless URI must be skipped before probing
                  bitrateBitsPerSecond: 128000,
                  containerName: 'mp4',
                  clientProfile: YouTubeClientProfile.androidVr,
                ),
              ],
              YouTubeClientProfile.tv: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri.parse('https://audio.example/tv_403'),
                  bitrateBitsPerSecond: 128000,
                  containerName: 'mp4',
                  clientProfile: YouTubeClientProfile.tv,
                ),
              ],
              YouTubeClientProfile.ios: <YouTubeAudioCandidate>[
                YouTubeAudioCandidate(
                  url: Uri.parse('https://audio.example/ios_ok?clen=5000'),
                  bitrateBitsPerSecond: 128000,
                  containerName: 'mp4',
                  codec: 'mp4a.40.2',
                  contentLength: 5000,
                  clientProfile: YouTubeClientProfile.ios,
                ),
              ],
            };
        probeResultsByBaseUrl['https://audio.example/tv_403'] =
            const YouTubeProbeResult(statusCode: 403, bytesRead: 0);
        probeResultsByBaseUrl['https://audio.example/ios_ok'] =
            const YouTubeProbeResult(
              statusCode: 206,
              bytesRead: 1024,
              totalLength: 5000,
            );

        final ResolvedAudioStream resolved = await resolver.resolveAudioStream(
          'https://www.youtube.com/watch?v=$id',
        );
        expect(resolved.streamUri.toString(), contains('ios_ok'));
        expect(gateway.requestedProfiles, <YouTubeClientProfile>[
          YouTubeClientProfile.androidVr,
          YouTubeClientProfile.tv,
          YouTubeClientProfile.ios,
        ]);
        // Only TV and iOS were probed; empty URI was never sent to probe.
        expect(probeCalls, hasLength(2));
      },
    );
  });
}
