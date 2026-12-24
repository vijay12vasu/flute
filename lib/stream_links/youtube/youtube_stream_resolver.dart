import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../core/network/network_speed_tracker.dart';
import '../../online_music/shared_http_client.dart';
import '../stream_link_models.dart';
import '../stream_link_resolver.dart';

/// Ordered YouTube InnerTube client profiles used to fetch manifests and avoid
/// 403 / PO-token blocks on Android ExoPlayer.
enum YouTubeClientProfile {
  androidVr('ANDROID_VR'),
  tv('TVHTML5'),
  ios('IOS'),
  android('ANDROID'),
  defaultClients('DEFAULT');

  const YouTubeClientProfile(this.label);

  /// Human-readable diagnostic client identifier.
  final String label;

  /// Fallback order prioritized for mobile audio playback stability.
  static const List<YouTubeClientProfile> fallbackOrder =
      <YouTubeClientProfile>[
        YouTubeClientProfile.androidVr,
        YouTubeClientProfile.tv,
        YouTubeClientProfile.ios,
        YouTubeClientProfile.android,
        YouTubeClientProfile.defaultClients,
      ];

  /// HTTP `User-Agent` matching the InnerTube client context that signed URLs.
  String get userAgent {
    switch (this) {
      case YouTubeClientProfile.androidVr:
        return (YoutubeApiClient
                    .androidVr
                    .payload['context']?['client']?['userAgent']
                as String?) ??
            YoutubeHttpClient.defaultHeaders['user-agent']!;
      case YouTubeClientProfile.tv:
        return (YoutubeApiClient.tv.payload['context']?['client']?['userAgent']
                as String?) ??
            YoutubeHttpClient.defaultHeaders['user-agent']!;
      case YouTubeClientProfile.ios:
        return (YoutubeApiClient.ios.payload['context']?['client']?['userAgent']
                as String?) ??
            YoutubeHttpClient.defaultHeaders['user-agent']!;
      case YouTubeClientProfile.android:
        return (YoutubeApiClient
                    .android
                    .payload['context']?['client']?['userAgent']
                as String?) ??
            YoutubeHttpClient.defaultHeaders['user-agent']!;
      case YouTubeClientProfile.defaultClients:
        return (YoutubeApiClient
                    .androidSdkless
                    .payload['context']?['client']?['userAgent']
                as String?) ??
            YoutubeHttpClient.defaultHeaders['user-agent']!;
    }
  }

  /// Explicit `ytClients` list passed to `StreamClient.getManifest`, or `null`
  /// for library defaults.
  List<YoutubeApiClient>? get ytClients {
    switch (this) {
      case YouTubeClientProfile.androidVr:
        return const <YoutubeApiClient>[YoutubeApiClient.androidVr];
      case YouTubeClientProfile.tv:
        return const <YoutubeApiClient>[YoutubeApiClient.tv];
      case YouTubeClientProfile.ios:
        return <YoutubeApiClient>[YoutubeApiClient.ios];
      case YouTubeClientProfile.android:
        return const <YoutubeApiClient>[YoutubeApiClient.android];
      case YouTubeClientProfile.defaultClients:
        return null;
    }
  }
}

/// Candidate audio or fallback muxed stream extracted from YouTube manifest
/// metadata.
@immutable
class YouTubeAudioCandidate {
  /// Creates a [YouTubeAudioCandidate].
  const YouTubeAudioCandidate({
    required this.url,
    required this.bitrateBitsPerSecond,
    required this.containerName,
    this.mimeType,
    this.codec = '',
    this.contentLength,
    this.isMuxed = false,
    this.clientProfile = YouTubeClientProfile.androidVr,
  });

  final Uri url;
  final int bitrateBitsPerSecond;
  final String containerName;
  final String? mimeType;
  final String codec;
  final int? contentLength;
  final bool isMuxed;
  final YouTubeClientProfile clientProfile;

  bool get isMp4Aac {
    final String lowerContainer = containerName.toLowerCase();
    final String lowerMime = (mimeType ?? '').toLowerCase();
    final String lowerCodec = codec.toLowerCase();
    return lowerContainer == 'mp4' ||
        lowerContainer == 'm4a' ||
        lowerCodec.contains('mp4a') ||
        lowerMime.contains('audio/mp4');
  }

  bool get isWebmOpus {
    final String lowerContainer = containerName.toLowerCase();
    final String lowerMime = (mimeType ?? '').toLowerCase();
    final String lowerCodec = codec.toLowerCase();
    return lowerContainer == 'webm' ||
        lowerCodec.contains('opus') ||
        lowerMime.contains('audio/webm');
  }

  /// Normalized MIME type suitable for ExoPlayer `StreamAudioResponse`.
  String get normalizedContentType {
    if (isMp4Aac) {
      return isMuxed ? 'video/mp4' : 'audio/mp4';
    }
    if (isWebmOpus) {
      return isMuxed ? 'video/webm' : 'audio/webm';
    }
    final String raw = mimeType?.split(';').first.trim() ?? '';
    if (raw.isNotEmpty) {
      return raw;
    }
    return isMuxed ? 'video/mp4' : 'audio/mp4';
  }
}

/// Abstract gateway wrapping `youtube_explode_dart` network operations so unit
/// tests can mock YouTube video/manifest responses cleanly without network calls.
abstract interface class YouTubeClientGateway {
  /// Fetches basic video metadata for [videoId].
  Future<({String title, Duration? duration, bool isLive})> getVideoInfo(
    String videoId,
  );

  /// Fetches available `audioOnly` streams (and optional `muxed` fallbacks) for
  /// [videoId] using the specified [clientProfile].
  Future<List<YouTubeAudioCandidate>> getAudioOnlyStreams(
    String videoId, {
    YouTubeClientProfile clientProfile = YouTubeClientProfile.androidVr,
  });
}

/// Result returned when verifying a candidate stream's initial byte range
/// (`range=0-1023`).
@immutable
class YouTubeProbeResult {
  /// Creates a [YouTubeProbeResult].
  const YouTubeProbeResult({
    required this.statusCode,
    required this.bytesRead,
    this.totalLength,
  });

  final int statusCode;
  final int bytesRead;
  final int? totalLength;

  bool get isPlayable =>
      (statusCode == 200 || statusCode == 206) && bytesRead > 0;
}

/// Verifies a direct stream URL returns initial audio bytes via YouTube's
/// `&range=0-1023` query parameter before returning it to ExoPlayer.
typedef AudioStreamProbe = Future<YouTubeProbeResult> Function(
  Uri rangedUrl,
  Map<String, String> headers,
);

/// Default [YouTubeClientGateway] backed by `package:youtube_explode_dart`.
class ExplodeYouTubeClientGateway implements YouTubeClientGateway {
  /// Creates an [ExplodeYouTubeClientGateway].
  const ExplodeYouTubeClientGateway();

  @override
  Future<({String title, Duration? duration, bool isLive})> getVideoInfo(
    String videoId,
  ) async {
    final YoutubeExplode yt = YoutubeExplode();
    try {
      final Video video = await yt.videos.get(videoId);
      return (
        title: video.title,
        duration: video.duration,
        isLive: video.isLive,
      );
    } finally {
      yt.close();
    }
  }

  @override
  Future<List<YouTubeAudioCandidate>> getAudioOnlyStreams(
    String videoId, {
    YouTubeClientProfile clientProfile = YouTubeClientProfile.androidVr,
  }) async {
    final YoutubeExplode yt = YoutubeExplode();
    try {
      final StreamManifest manifest = await yt.videos.streams.getManifest(
        videoId,
        ytClients: clientProfile.ytClients,
      );
      final List<YouTubeAudioCandidate> audioOnly = manifest.audioOnly
          .where(
            (AudioOnlyStreamInfo info) =>
                info.url.host.trim().isNotEmpty &&
                (info.url.scheme == 'https' || info.url.scheme == 'http'),
          )
          .map(
            (AudioOnlyStreamInfo info) => YouTubeAudioCandidate(
              url: info.url,
              bitrateBitsPerSecond: info.bitrate.bitsPerSecond,
              containerName: info.container.name.toLowerCase(),
              mimeType: info.codec.mimeType,
              codec: info.audioCodec,
              contentLength: info.size.totalBytes > 0
                  ? info.size.totalBytes
                  : null,
              isMuxed: false,
              clientProfile: clientProfile,
            ),
          )
          .toList(growable: false);

      final List<YouTubeAudioCandidate> muxedFallback = manifest.muxed
          .where(
            (MuxedStreamInfo info) =>
                info.url.host.trim().isNotEmpty &&
                (info.url.scheme == 'https' || info.url.scheme == 'http'),
          )
          .map(
            (MuxedStreamInfo info) => YouTubeAudioCandidate(
              url: info.url,
              bitrateBitsPerSecond: info.bitrate.bitsPerSecond,
              containerName: info.container.name.toLowerCase(),
              mimeType: info.codec.mimeType,
              codec: info.audioCodec,
              contentLength: info.size.totalBytes > 0
                  ? info.size.totalBytes
                  : null,
              isMuxed: true,
              clientProfile: clientProfile,
            ),
          )
          .toList(growable: false);

      return <YouTubeAudioCandidate>[...audioOnly, ...muxedFallback];
    } finally {
      yt.close();
    }
  }
}

/// Appends or replaces YouTube's `range=<start>-<end>` query parameter on
/// a `googlevideo.com` URL.
Uri withYouTubeRangeQuery(Uri url, int startInclusive, int endInclusive) {
  final Map<String, String> params = Map<String, String>.from(
    url.queryParameters,
  );
  params['range'] = '$startInclusive-$endInclusive';
  return url.replace(queryParameters: params);
}

int? _extractTotalLength({
  int? declaredLength,
  Uri? url,
  String? contentRangeHeader,
  int? statusCode,
  int? headerContentLength,
}) {
  if (declaredLength != null && declaredLength > 0) {
    return declaredLength;
  }
  final String? clenParam = url?.queryParameters['clen'];
  if (clenParam != null) {
    final int? parsedClen = int.tryParse(clenParam);
    if (parsedClen != null && parsedClen > 0) {
      return parsedClen;
    }
  }
  if (contentRangeHeader != null) {
    final int slashIdx = contentRangeHeader.lastIndexOf('/');
    if (slashIdx >= 0 && slashIdx + 1 < contentRangeHeader.length) {
      final int? parsedRangeTotal = int.tryParse(
        contentRangeHeader.substring(slashIdx + 1).trim(),
      );
      if (parsedRangeTotal != null && parsedRangeTotal > 0) {
        return parsedRangeTotal;
      }
    }
  }
  if (statusCode == 200 &&
      headerContentLength != null &&
      headerContentLength > 0) {
    return headerContentLength;
  }
  return null;
}

/// Default HTTP `&range=0-1023` initial chunk probe backed by `package:http`.
Future<YouTubeProbeResult> defaultYouTubeStreamProbe(
  Uri rangedUrl,
  Map<String, String> headers,
) async {
  if (rangedUrl.host.trim().isEmpty ||
      (rangedUrl.scheme != 'https' && rangedUrl.scheme != 'http')) {
    return const YouTubeProbeResult(statusCode: 400, bytesRead: 0);
  }
  final http.Client client = SharedHttpClientPool.instance.acquire();
  try {
    final http.Request request = http.Request('GET', rangedUrl);
    request.headers.addAll(headers);
    final http.StreamedResponse response = await client
        .send(request)
        .timeout(const Duration(seconds: 10));
    int bytesRead = 0;
    await for (final List<int> chunk in response.stream) {
      bytesRead += chunk.length;
      if (bytesRead >= 1) {
        break;
      }
    }
    return YouTubeProbeResult(
      statusCode: response.statusCode,
      bytesRead: bytesRead,
      totalLength: _extractTotalLength(
        url: rangedUrl,
        contentRangeHeader: response.headers['content-range'],
        statusCode: response.statusCode,
        headerContentLength: response.contentLength,
      ),
    );
  } finally {
    SharedHttpClientPool.instance.release(client);
  }
}

class _CachedYouTubeStream {
  const _CachedYouTubeStream({required this.stream, required this.expiresAt});

  final ResolvedAudioStream stream;
  final DateTime expiresAt;
}

/// [StreamLinkResolver] supporting YouTube and YouTube Music share URLs and
/// strictly resolving verified, quality-tuned in-memory byte-range audio streams
/// with a RAM-only TTL cache and fast-start 192 KB chunks.
class YouTubeStreamResolver implements StreamLinkResolver {
  /// Creates a [YouTubeStreamResolver].
  YouTubeStreamResolver({
    YouTubeClientGateway? gateway,
    AudioStreamProbe? streamProbe,
    http.Client Function()? httpClientFactory,
    AudioQualityMode Function()? qualityProvider,
    this.cacheTtl = const Duration(minutes: 45),
    DateTime Function()? nowProvider,
  }) : _gateway = gateway ?? const ExplodeYouTubeClientGateway(),
       _streamProbe = streamProbe ?? defaultYouTubeStreamProbe,
       _customHttpClientFactory = httpClientFactory,
       _qualityProvider = qualityProvider ?? _defaultQuality,
       _nowProvider = nowProvider ?? DateTime.now;

  static AudioQualityMode _defaultQuality() => AudioQualityMode.balanced;

  static const int _probeMaxByteInclusive = 1023;
  static const int defaultChunkSizeBytes =
      128 * 1024; // 128 KB initial chunk size for fast playback start.
  static const Duration manifestFetchTimeout = Duration(milliseconds: 2200);
  static const Duration initialProbeTimeout = Duration(milliseconds: 1400);
  static const Duration failedVideoCacheTtl = Duration(minutes: 15);
  static const int _maxFastClientProfiles = 2;
  static const int _maxFastCandidatesPerVideo = 2;
  static const Duration chunkRequestTimeout = Duration(seconds: 4);

  final YouTubeClientGateway _gateway;
  final AudioStreamProbe _streamProbe;
  final http.Client Function()? _customHttpClientFactory;
  final AudioQualityMode Function() _qualityProvider;
  final Duration cacheTtl;
  final DateTime Function() _nowProvider;

  final Map<String, _CachedYouTubeStream> _streamCache =
      <String, _CachedYouTubeStream>{};
  final Map<String, DateTime> _failedVideoCache = <String, DateTime>{};

  static final RegExp _videoIdPattern = RegExp(r'^[a-zA-Z0-9_-]{11}$');

  static const Set<String> _supportedHosts = <String>{
    'youtu.be',
    'www.youtu.be',
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
  };

  @override
  String get sourceType => TrackSourceTypes.youtube;

  @override
  bool canHandle(Uri uri) => extractVideoId(uri) != null;

  @override
  void clearCache() {
    _streamCache.clear();
    _failedVideoCache.clear();
  }

  /// Extracts an 11-character YouTube video ID from supported URL formats.
  static String? extractVideoId(Uri uri) {
    final String host = uri.host.toLowerCase();
    if (!_supportedHosts.contains(host)) {
      return null;
    }

    String? candidate;
    final List<String> segments = uri.pathSegments
        .where((String s) => s.trim().isNotEmpty)
        .toList(growable: false);

    if (host == 'youtu.be' || host == 'www.youtu.be') {
      if (segments.isNotEmpty) {
        candidate = segments.first;
      }
    } else if (segments.isNotEmpty && segments.first == 'watch') {
      candidate = uri.queryParameters['v'];
    } else if (segments.length >= 2 &&
        (segments.first == 'shorts' || segments.first == 'live')) {
      candidate = segments[1];
    } else if (uri.queryParameters.containsKey('v')) {
      candidate = uri.queryParameters['v'];
    }

    if (candidate == null) {
      return null;
    }
    final String cleaned = candidate.trim();
    return _videoIdPattern.hasMatch(cleaned) ? cleaned : null;
  }

  /// Normalizes any supported YouTube URL into a canonical `watch?v=<id>` URL.
  static String canonicalWatchUrl(String videoId) =>
      'https://www.youtube.com/watch?v=$videoId';

  /// Cleans whitespace from YouTube video titles into a readable song title.
  static String cleanVideoTitle(String rawTitle) {
    final String cleaned = rawTitle.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) {
      return 'YouTube Audio';
    }
    return cleaned;
  }

  @override
  Future<StreamLinkMetadata> fetchMetadata(Uri uri) async {
    final String? videoId = extractVideoId(uri);
    if (videoId == null) {
      throw const StreamLinkException(
        'Invalid YouTube video URL.',
        code: 'invalid_youtube_url',
      );
    }

    try {
      final ({String title, Duration? duration, bool isLive}) info =
          await _gateway.getVideoInfo(videoId);
      if (info.isLive) {
        throw const StreamLinkException(
          'Live YouTube streams are not supported yet.',
          code: 'live_stream_unsupported',
        );
      }

      final AudioQualityMode activeQuality = _qualityProvider();
      YouTubeAudioCandidate? best;
      Object? lastClientError;
      for (final YouTubeClientProfile profile
          in YouTubeClientProfile.fallbackOrder.take(_maxFastClientProfiles)) {
        try {
          final List<YouTubeAudioCandidate> candidates = await _gateway
              .getAudioOnlyStreams(videoId, clientProfile: profile)
              .timeout(manifestFetchTimeout);
          if (candidates.isNotEmpty) {
            best = sortCandidatesForQuality(candidates, activeQuality).first;
            break;
          }
        } catch (error) {
          lastClientError = error;
        }
      }

      if (best == null) {
        if (lastClientError is VideoUnavailableException) {
          throw lastClientError;
        }
        if (lastClientError is VideoUnplayableException) {
          throw lastClientError;
        }
        throw const StreamLinkException(
          'No audio-only stream is available for this video.',
          code: 'no_audio_stream',
          isUnavailable: true,
        );
      }

      return StreamLinkMetadata(
        sourceType: sourceType,
        canonicalUrl: canonicalWatchUrl(videoId),
        remoteId: 'yt:$videoId',
        title: cleanVideoTitle(info.title),
        durationMs: info.duration?.inMilliseconds,
        mimeType: best.normalizedContentType,
      );
    } on StreamLinkException {
      rethrow;
    } on VideoUnavailableException catch (error) {
      throw StreamLinkException(
        'YouTube video is unavailable: ${error.message}',
        code: 'video_unavailable',
        isUnavailable: true,
      );
    } on VideoUnplayableException catch (error) {
      throw StreamLinkException(
        'YouTube video is unplayable: ${error.message}',
        code: 'video_unplayable',
        isUnavailable: true,
      );
    } catch (error) {
      throw StreamLinkException(
        'Could not load YouTube metadata: $error',
        code: 'youtube_metadata_error',
        isUnavailable: _looksUnavailableError(error),
      );
    }
  }

  @override
  Future<String> resolveAudioStreamUrl(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async {
    final ResolvedAudioStream resolved = await resolveAudioStream(
      sourceUrl,
      quality: quality,
      forceRefresh: forceRefresh,
    );
    return resolved.streamUri.toString();
  }

  @override
  Future<ResolvedAudioStream> resolveAudioStream(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) async {
    final Uri? uri = Uri.tryParse(sourceUrl.trim());
    final String? videoId = uri == null ? null : extractVideoId(uri);
    if (videoId == null) {
      throw const StreamLinkException(
        'Invalid YouTube source URL.',
        code: 'invalid_youtube_url',
        isUnavailable: true,
      );
    }

    final AudioQualityMode effectiveQuality = quality ?? _qualityProvider();
    final String cacheKey = '$videoId:${effectiveQuality.storageKey}';
    final DateTime now = _nowProvider().toUtc();

    final DateTime? failedUntil = _failedVideoCache[videoId];
    if (failedUntil != null) {
      if (now.isBefore(failedUntil)) {
        throw const StreamLinkException(
          'This YouTube upload recently failed stream checks.',
          code: 'youtube_negative_cache',
          isUnavailable: true,
        );
      }
      _failedVideoCache.remove(videoId);
    }

    if (forceRefresh) {
      _streamCache.remove(cacheKey);
    } else {
      final _CachedYouTubeStream? cached = _streamCache[cacheKey];
      if (cached != null) {
        if (now.isBefore(cached.expiresAt)) {
          return cached.stream;
        }
        _streamCache.remove(cacheKey);
      }
    }

    final Stopwatch latencyWatch = Stopwatch()..start();
    int? lastProbeStatus;
    Object? lastClientError;
    bool sawPlayableCandidates = false;
    bool allClientsUnavailable = true;

    for (final YouTubeClientProfile profile
        in YouTubeClientProfile.fallbackOrder) {
      List<YouTubeAudioCandidate> candidates;
      try {
        candidates = await _gateway
            .getAudioOnlyStreams(videoId, clientProfile: profile)
            .timeout(manifestFetchTimeout);
      } on VideoUnavailableException catch (error) {
        lastClientError = error;
        continue;
      } on VideoUnplayableException catch (error) {
        lastClientError = error;
        continue;
      } catch (error) {
        allClientsUnavailable = false;
        lastClientError = error;
        continue;
      }

      if (candidates.isEmpty) {
        continue;
      }

      final List<YouTubeAudioCandidate> validCandidates = candidates
          .where(
            (YouTubeAudioCandidate c) =>
                c.url.host.trim().isNotEmpty &&
                (c.url.scheme == 'https' || c.url.scheme == 'http'),
          )
          .toList(growable: false);
      if (validCandidates.isEmpty) {
        continue;
      }

      sawPlayableCandidates = true;
      allClientsUnavailable = false;
      final List<YouTubeAudioCandidate> sorted = sortCandidatesForQuality(
        validCandidates,
        effectiveQuality,
      );

      int probesUsedForProfile = 0;
      for (final YouTubeAudioCandidate candidate in sorted) {
        if (probesUsedForProfile >= _maxFastCandidatesPerVideo) break;
        probesUsedForProfile++;
        final Map<String, String> headers = <String, String>{
          'User-Agent': candidate.clientProfile.userAgent,
        };
        final Uri probeUrl = withYouTubeRangeQuery(
          candidate.url,
          0,
          _probeMaxByteInclusive,
        );

        try {
          final YouTubeProbeResult probe = await _streamProbe(
            probeUrl,
            headers,
          ).timeout(initialProbeTimeout);
          lastProbeStatus = probe.statusCode;
          if (probe.isPlayable) {
            latencyWatch.stop();
            NetworkSpeedTracker.instance.recordLatency(latencyWatch.elapsed);
            final int? totalLength =
                _extractTotalLength(
                  declaredLength: candidate.contentLength,
                  url: candidate.url,
                ) ??
                probe.totalLength;
            final String contentType = candidate.normalizedContentType;
            final DateTime? urlExpiry = _parseExpiry(candidate.url);

            final ResolvedAudioStream resolved = ResolvedAudioStream(
              streamUri: candidate.url,
              headers: headers,
              expiresAt: urlExpiry,
              contentLength: totalLength,
              contentType: contentType,
              byteStreamFactory: (int start, int end) => _openByteRangeStream(
                baseUrl: candidate.url,
                headers: headers,
                startInclusive: start,
                endExclusive: end,
              ),
            );

            DateTime cacheExpiry = now.add(cacheTtl);
            if (urlExpiry != null) {
              final DateTime safeUrlExpiry = urlExpiry.subtract(
                const Duration(minutes: 2),
              );
              if (safeUrlExpiry.isBefore(cacheExpiry)) {
                cacheExpiry = safeUrlExpiry;
              }
            }
            if (now.isBefore(cacheExpiry)) {
              _streamCache[cacheKey] = _CachedYouTubeStream(
                stream: resolved,
                expiresAt: cacheExpiry,
              );
            }

            _failedVideoCache.remove(videoId);

            return resolved;
          }
        } catch (error) {
          lastClientError = error;
        }
      }
    }

    if (lastProbeStatus != null) {
      _rememberFailedVideo(videoId, now);
      throw StreamLinkException(
        'YouTube rejected audio playback (HTTP $lastProbeStatus). Please try again.',
        code: 'youtube_stream_blocked',
        isUnavailable: false,
      );
    }

    if (lastClientError is VideoUnavailableException) {
      _rememberFailedVideo(videoId, now);
      throw StreamLinkException(
        'YouTube video is unavailable: ${lastClientError.message}',
        code: 'video_unavailable',
        isUnavailable: allClientsUnavailable,
      );
    }

    if (lastClientError is VideoUnplayableException) {
      _rememberFailedVideo(videoId, now);
      throw StreamLinkException(
        'YouTube video is unplayable: ${lastClientError.message}',
        code: 'video_unplayable',
        isUnavailable: allClientsUnavailable,
      );
    }

    if (!sawPlayableCandidates && lastClientError != null) {
      _rememberFailedVideo(videoId, now);
      throw StreamLinkException(
        'Could not resolve YouTube audio stream: $lastClientError',
        code: 'youtube_stream_error',
        isUnavailable: _looksUnavailableError(lastClientError),
      );
    }

    _rememberFailedVideo(videoId, now);
    throw const StreamLinkException(
      'No playable audio-only stream found for this YouTube track.',
      code: 'no_audio_stream',
      isUnavailable: true,
    );
  }

  void _rememberFailedVideo(String videoId, DateTime now) {
    if (_failedVideoCache.length >= 256) {
      _failedVideoCache.remove(_failedVideoCache.keys.first);
    }
    _failedVideoCache[videoId] = now.add(failedVideoCacheTtl);
  }

  @visibleForTesting
  bool isVideoNegativeCached(String videoId) {
    final DateTime? expiresAt = _failedVideoCache[videoId];
    if (expiresAt == null) return false;
    if (!_nowProvider().toUtc().isBefore(expiresAt)) {
      _failedVideoCache.remove(videoId);
      return false;
    }
    return true;
  }

  /// Sorts [candidates] placing `audioOnly` streams strictly ahead of `muxed`
  /// fallbacks, then ordering by [quality] bitrate target and container compatibility.
  @visibleForTesting
  static List<YouTubeAudioCandidate> sortCandidatesForQuality(
    List<YouTubeAudioCandidate> candidates,
    AudioQualityMode quality,
  ) {
    final List<YouTubeAudioCandidate>
    sorted = List<YouTubeAudioCandidate>.from(candidates)
      ..sort((YouTubeAudioCandidate a, YouTubeAudioCandidate b) {
        if (a.isMuxed != b.isMuxed) {
          return a.isMuxed ? 1 : -1;
        }

        switch (quality) {
          case AudioQualityMode.lowData:
            final int maxPref = quality.maxPreferredBitrateBps ?? 72000;
            final bool aWithin = a.bitrateBitsPerSecond <= maxPref;
            final bool bWithin = b.bitrateBitsPerSecond <= maxPref;
            if (aWithin != bWithin) {
              return aWithin ? -1 : 1;
            }
            if (aWithin && bWithin) {
              final int target = quality.targetBitrateBps ?? 56000;
              final int aDist = (a.bitrateBitsPerSecond - target).abs();
              final int bDist = (b.bitrateBitsPerSecond - target).abs();
              if (aDist != bDist) {
                return aDist.compareTo(bDist);
              }
              return _containerRank(b).compareTo(_containerRank(a));
            }
            // If all available streams exceed 72 kbps, minimize bandwidth usage.
            final int cmpLow = a.bitrateBitsPerSecond.compareTo(
              b.bitrateBitsPerSecond,
            );
            return cmpLow != 0
                ? cmpLow
                : _containerRank(b).compareTo(_containerRank(a));

          case AudioQualityMode.balanced:
            final int target = quality.targetBitrateBps ?? 112000;
            final int aDist = (a.bitrateBitsPerSecond - target).abs();
            final int bDist = (b.bitrateBitsPerSecond - target).abs();
            // Treat candidates within 16 kbps of the same tier so MP4/AAC
            // takes precedence over WebM on near-equal bitrates (~96-128 kbps).
            if ((aDist - bDist).abs() <= 16000 &&
                _containerRank(a) != _containerRank(b)) {
              return _containerRank(b).compareTo(_containerRank(a));
            }
            if (aDist != bDist) {
              return aDist.compareTo(bDist);
            }
            return _containerRank(b).compareTo(_containerRank(a));

          case AudioQualityMode.high:
            final int containerCmp = _containerRank(b)
                .compareTo(_containerRank(a));
            if (containerCmp != 0) {
              return containerCmp;
            }
            return b.bitrateBitsPerSecond.compareTo(a.bitrateBitsPerSecond);
        }
      });
    return sorted;
  }

  static int _containerRank(YouTubeAudioCandidate candidate) {
    if (candidate.isMp4Aac) {
      return 2;
    }
    if (candidate.isWebmOpus) {
      return 1;
    }
    return 0;
  }

  /// Streams exact `[startInclusive, endExclusive)` bytes purely in memory using
  /// YouTube's `&range=start-end` query parameter in 192 KB chunks.
  Stream<List<int>> _openByteRangeStream({
    required Uri baseUrl,
    required Map<String, String> headers,
    required int startInclusive,
    required int endExclusive,
  }) async* {
    if (endExclusive <= startInclusive) {
      return;
    }

    final http.Client client = SharedHttpClientPool.instance.acquire(
      customFactory: _customHttpClientFactory,
    );
    try {
      int cursor = startInclusive;
      while (cursor < endExclusive) {
        final int nextExclusive =
            (cursor + defaultChunkSizeBytes) < endExclusive
            ? (cursor + defaultChunkSizeBytes)
            : endExclusive;
        final Uri chunkUrl = withYouTubeRangeQuery(
          baseUrl,
          cursor,
          nextExclusive - 1,
        );

        http.StreamedResponse? response;
        Object? lastChunkError;
        for (int attempt = 0; attempt < 2; attempt++) {
          final http.Request request = http.Request('GET', chunkUrl);
          request.headers.addAll(headers);
          try {
            response = await client.send(request).timeout(chunkRequestTimeout);
            break;
          } catch (error) {
            lastChunkError = error;
            if (attempt == 1) {
              rethrow;
            }
          }
        }
        if (response == null) {
          throw StreamLinkException(
            'YouTube stream chunk timed out: $lastChunkError',
            code: 'youtube_chunk_timeout',
          );
        }
        if (response.statusCode == 416) {
          await response.stream.drain<void>();
          break;
        }
        if (response.statusCode != 200 && response.statusCode != 206) {
          await response.stream.drain<void>();
          throw StreamLinkException(
            'YouTube stream chunk failed (HTTP ${response.statusCode}).',
            code: 'youtube_chunk_${response.statusCode}',
          );
        }

        int receivedThisChunk = 0;
        await for (final List<int> data in response.stream) {
          if (data.isEmpty) {
            continue;
          }
          receivedThisChunk += data.length;
          yield data;
        }
        if (receivedThisChunk == 0) {
          break;
        }
        cursor += receivedThisChunk;
      }
    } finally {
      SharedHttpClientPool.instance.release(
        client,
        customFactory: _customHttpClientFactory,
      );
    }
  }

  DateTime? _parseExpiry(Uri url) {
    final String? expireParam = url.queryParameters['expire'];
    if (expireParam == null) {
      return null;
    }
    final int? epochSeconds = int.tryParse(expireParam);
    if (epochSeconds == null || epochSeconds <= 0) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(
      epochSeconds * 1000,
      isUtc: true,
    );
  }

  bool _looksUnavailableError(Object error) {
    final String msg = error.toString().toLowerCase();
    return msg.contains('unavailable') ||
        msg.contains('unplayable') ||
        msg.contains('private video') ||
        msg.contains('removed');
  }
}
