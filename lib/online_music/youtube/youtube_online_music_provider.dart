import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../../stream_links/stream_link_models.dart';
import '../../stream_links/youtube/youtube_stream_resolver.dart';
import '../online_music_models.dart';
import '../online_music_provider.dart';

/// Raw catalog video record returned by [YouTubeCatalogGateway].
@immutable
class YouTubeCatalogEntry {
  /// Creates a [YouTubeCatalogEntry].
  const YouTubeCatalogEntry({
    required this.videoId,
    required this.title,
    required this.author,
    this.duration,
    this.isLive = false,
    this.artworkUrl,
  });

  final String videoId;
  final String title;
  final String author;
  final Duration? duration;
  final bool isLive;
  final String? artworkUrl;
}

/// Abstract gateway isolating `package:youtube_explode_dart` search and
/// playlist calls for clean unit testing without live YouTube requests.
abstract interface class YouTubeCatalogGateway {
  /// Searches YouTube videos for [query] starting at 1-based [page].
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  });

  /// Fetches metadata for a single [videoId].
  Future<YouTubeCatalogEntry> getVideo(String videoId);

  /// Fetches the title and video list of a YouTube playlist [playlistId].
  Future<({String title, List<YouTubeCatalogEntry> entries})> getPlaylist(
    String playlistId,
  );
}

/// Production [YouTubeCatalogGateway] backed by `youtube_explode_dart`.
class ExplodeYouTubeCatalogGateway implements YouTubeCatalogGateway {
  /// Creates an [ExplodeYouTubeCatalogGateway].
  ExplodeYouTubeCatalogGateway();

  final LinkedHashMap<String, VideoSearchList> _pageCursors =
      LinkedHashMap<String, VideoSearchList>();

  @override
  Future<({List<YouTubeCatalogEntry> entries, bool hasMore})> searchVideos(
    String query, {
    int page = 1,
  }) async {
    final YoutubeExplode yt = YoutubeExplode();
    try {
      final String normKey = query.trim().toLowerCase();
      VideoSearchList? list;
      if (page <= 1) {
        list = await yt.search
            .search(query)
            .timeout(const Duration(seconds: 12));
      } else {
        final VideoSearchList? prev = _pageCursors['$normKey:${page - 1}'];
        if (prev != null) {
          list = await prev.nextPage().timeout(const Duration(seconds: 12));
        }
      }

      if (list == null) {
        return (entries: const <YouTubeCatalogEntry>[], hasMore: false);
      }

      while (_pageCursors.length >= 20) {
        _pageCursors.remove(_pageCursors.keys.first);
      }
      _pageCursors['$normKey:$page'] = list;

      final List<YouTubeCatalogEntry> mapped = list
          .map(_mapVideo)
          .toList(growable: false);
      return (entries: mapped, hasMore: mapped.isNotEmpty);
    } finally {
      yt.close();
    }
  }

  @override
  Future<YouTubeCatalogEntry> getVideo(String videoId) async {
    final YoutubeExplode yt = YoutubeExplode();
    try {
      final Video video = await yt.videos
          .get(videoId)
          .timeout(const Duration(seconds: 10));
      return _mapVideo(video);
    } finally {
      yt.close();
    }
  }

  @override
  Future<({String title, List<YouTubeCatalogEntry> entries})> getPlaylist(
    String playlistId,
  ) async {
    final YoutubeExplode yt = YoutubeExplode();
    try {
      final Playlist playlist = await yt.playlists
          .get(playlistId)
          .timeout(const Duration(seconds: 12));
      final List<YouTubeCatalogEntry> entries = <YouTubeCatalogEntry>[];
      await (() async {
        await for (final Video video in yt.playlists.getVideos(playlistId)) {
          entries.add(_mapVideo(video));
        }
      })().timeout(const Duration(seconds: 25));
      return (
        title: playlist.title.trim().isNotEmpty
            ? playlist.title.trim()
            : 'Imported YouTube Playlist',
        entries: List<YouTubeCatalogEntry>.unmodifiable(entries),
      );
    } finally {
      yt.close();
    }
  }

  static YouTubeCatalogEntry _mapVideo(Video video) {
    final String id = video.id.value;
    final String thumb = video.thumbnails.highResUrl.trim().isNotEmpty
        ? video.thumbnails.highResUrl.trim()
        : video.thumbnails.mediumResUrl.trim();
    return YouTubeCatalogEntry(
      videoId: id,
      title: video.title,
      author: video.author,
      duration: video.duration,
      isLive: video.isLive,
      artworkUrl: thumb.isNotEmpty
          ? thumb.replaceFirst('http://', 'https://')
          : 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
    );
  }
}

/// YouTube implementation of [OnlineMusicProvider], strictly isolated inside
/// `lib/online_music/youtube/`.
///
/// Filters out YouTube Shorts (`< 30s`), live streams, and long non-music
/// videos (`> 20 min`), and streams purely in memory through
/// [YouTubeStreamResolver] without caching audio files locally.
class YouTubeOnlineMusicProvider implements OnlineMusicProvider {
  /// Creates a [YouTubeOnlineMusicProvider].
  YouTubeOnlineMusicProvider({
    YouTubeCatalogGateway? gateway,
    YouTubeStreamResolver? streamResolver,
    AudioQualityMode Function()? qualityProvider,
    this.searchCacheTtl = const Duration(minutes: 10),
    DateTime Function()? nowProvider,
  }) : _gateway = gateway ?? ExplodeYouTubeCatalogGateway(),
       _streamResolver =
           streamResolver ??
           YouTubeStreamResolver(qualityProvider: qualityProvider),
       _nowProvider = nowProvider ?? DateTime.now;

  static const Duration minMusicDuration = Duration(seconds: 30);
  static const Duration maxMusicDuration = Duration(minutes: 20);
  static const int _maxSearchCacheEntries = 30;

  static final RegExp _topicSuffix = RegExp(
    r'\s*-\s*topic$',
    caseSensitive: false,
  );

  final YouTubeCatalogGateway _gateway;
  final YouTubeStreamResolver _streamResolver;
  final Duration searchCacheTtl;
  final DateTime Function() _nowProvider;

  final LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>
  _searchCache =
      LinkedHashMap<String, ({OnlineSearchPage page, DateTime expiresAt})>();

  @override
  String get providerId => OnlineSourceProviders.youtube;

  /// Extracts a YouTube playlist ID from [uri] if present.
  static String? extractPlaylistId(Uri uri) {
    final String host = uri.host.toLowerCase();
    final bool isYouTubeHost =
        host == 'youtu.be' ||
        host == 'www.youtu.be' ||
        host == 'youtube.com' ||
        host.endsWith('.youtube.com');
    if (!isYouTubeHost) {
      return null;
    }
    final String? listId = uri.queryParameters['list']?.trim();
    if (listId == null || listId.isEmpty) {
      return null;
    }
    if (uri.pathSegments.contains('playlist') ||
        YouTubeStreamResolver.extractVideoId(uri) == null) {
      return listId;
    }
    return null;
  }

  /// Extracts a single YouTube video ID from [uri] if valid.
  static String? extractVideoId(Uri uri) =>
      YouTubeStreamResolver.extractVideoId(uri);

  /// Whether [entry] represents a real music track (not a `< 30s` Short,
  /// live stream, or `> 20 min` non-music upload).
  static bool isEligibleMusicEntry(YouTubeCatalogEntry entry) {
    if (entry.isLive || entry.videoId.trim().isEmpty) {
      return false;
    }
    final Duration? d = entry.duration;
    if (d == null || d < minMusicDuration || d > maxMusicDuration) {
      return false;
    }
    final String title = entry.title.trim();
    if (title.isEmpty ||
        RegExp(r'#\s*shorts?\b', caseSensitive: false).hasMatch(title)) {
      return false;
    }
    return true;
  }

  /// Maps a [YouTubeCatalogEntry] into an [OnlineTrackResult].
  static OnlineTrackResult toTrackResult(YouTubeCatalogEntry entry) {
    final String cleanArtist = entry.author.replaceAll(_topicSuffix, '').trim();
    final String artwork = (entry.artworkUrl?.trim().isNotEmpty ?? false)
        ? entry.artworkUrl!.trim().replaceFirst('http://', 'https://')
        : 'https://i.ytimg.com/vi/${entry.videoId}/hqdefault.jpg';

    return OnlineTrackResult(
      providerId: OnlineSourceProviders.youtube,
      remoteId: entry.videoId,
      title: entry.title.trim(),
      encryptedMediaUrl: 'https://www.youtube.com/watch?v=${entry.videoId}',
      durationMs: entry.duration?.inMilliseconds,
      supports320kbps: false,
      artist: cleanArtist.isEmpty ? null : cleanArtist,
      artworkUrl: artwork,
    );
  }

  @override
  Future<OnlineSearchPage> searchSongs(
    String query, {
    int page = 1,
    int limit = 30,
    OnlineSearchSourceFilter sourceFilter = OnlineSearchSourceFilter.all,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return OnlineSearchPage(
        items: const <OnlineTrackResult>[],
        page: page,
        hasMore: false,
        total: 0,
      );
    }

    final int effectivePage = page < 1 ? 1 : page;
    final String cacheKey = '${trimmed.toLowerCase()}:$effectivePage:$limit';
    final DateTime now = _nowProvider().toUtc();
    final ({OnlineSearchPage page, DateTime expiresAt})? cached =
        _searchCache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        return cached.page;
      }
      _searchCache.remove(cacheKey);
    }

    try {
      final ({List<YouTubeCatalogEntry> entries, bool hasMore}) raw =
          await _gateway.searchVideos(trimmed, page: effectivePage);
      final List<OnlineTrackResult> items = raw.entries
          .where(isEligibleMusicEntry)
          .take(limit)
          .map(toTrackResult)
          .toList(growable: false);
      final OnlineSearchPage resultPage = OnlineSearchPage(
        items: List<OnlineTrackResult>.unmodifiable(items),
        page: effectivePage,
        hasMore: raw.hasMore && items.isNotEmpty,
        total: items.length,
      );
      while (_searchCache.length >= _maxSearchCacheEntries) {
        _searchCache.remove(_searchCache.keys.first);
      }
      _searchCache[cacheKey] = (
        page: resultPage,
        expiresAt: now.add(searchCacheTtl),
      );
      return resultPage;
    } on SocketException catch (error) {
      throw OnlineMusicException(
        'Offline or network unavailable: ${error.message}',
        code: 'network_error',
        isNetworkError: true,
      );
    } on TimeoutException {
      throw const OnlineMusicException(
        'YouTube search timed out. Please try again.',
        code: 'network_timeout',
        isNetworkError: true,
      );
    } on OnlineMusicException {
      rethrow;
    } catch (error) {
      throw OnlineMusicException(
        'Failed to search YouTube: $error',
        code: 'youtube_search_error',
      );
    }
  }

  /// Resolves single video metadata from any YouTube/YouTube Music/Shorts URL.
  Future<OnlineTrackResult> resolveSingleVideo(Uri uri) async {
    final String? videoId = extractVideoId(uri);
    if (videoId == null) {
      throw const OnlineMusicException(
        'Invalid YouTube video URL.',
        code: 'invalid_youtube_url',
      );
    }
    try {
      final YouTubeCatalogEntry entry = await _gateway.getVideo(videoId);
      if (entry.isLive) {
        throw const OnlineMusicException(
          'Live YouTube streams cannot be added.',
          code: 'live_stream_unsupported',
        );
      }
      return toTrackResult(entry);
    } on OnlineMusicException {
      rethrow;
    } catch (error) {
      throw OnlineMusicException(
        'Could not fetch YouTube video details: $error',
        code: 'youtube_video_error',
      );
    }
  }

  /// Imports all eligible songs inside a YouTube playlist URL.
  Future<OnlinePlaylistImportResult> importPlaylist(Uri uri) async {
    final String? playlistId = extractPlaylistId(uri);
    if (playlistId == null) {
      throw const OnlineMusicException(
        'Invalid YouTube playlist URL.',
        code: 'invalid_youtube_playlist',
      );
    }
    try {
      final ({String title, List<YouTubeCatalogEntry> entries}) raw =
          await _gateway.getPlaylist(playlistId);
      final List<OnlineTrackResult> tracks = raw.entries
          .where((YouTubeCatalogEntry e) {
            if (e.isLive ||
                e.videoId.trim().isEmpty ||
                e.title.trim().isEmpty) {
              return false;
            }
            final Duration? d = e.duration;
            return d == null ||
                (d >= const Duration(seconds: 15) &&
                    d <= const Duration(minutes: 25));
          })
          .map(toTrackResult)
          .toList(growable: false);

      if (tracks.isEmpty) {
        throw const OnlineMusicException(
          'No playable songs found in this YouTube playlist.',
          code: 'empty_youtube_playlist',
        );
      }

      return OnlinePlaylistImportResult(
        playlistTitle: raw.title,
        tracks: List<OnlineTrackResult>.unmodifiable(tracks),
        sourceUrl: uri.toString(),
      );
    } on OnlineMusicException {
      rethrow;
    } catch (error) {
      throw OnlineMusicException(
        'Failed to import YouTube playlist: $error',
        code: 'youtube_playlist_error',
      );
    }
  }

  @override
  Future<ResolvedAudioStream> resolvePlayableStream(
    String streamToken,
    AudioQualityMode quality, {
    String? sourceProvider,
    int retryStep = 0,
    bool forceRefresh = false,
  }) async {
    final List<AudioQualityMode> ladder = _qualityStepLadder(quality);
    if (retryStep < 0 || retryStep >= ladder.length) {
      throw const OnlineMusicException(
        'No lower bitrate fallbacks remaining for YouTube track.',
        code: 'online_fallbacks_exhausted',
      );
    }
    try {
      return await _streamResolver.resolveAudioStream(
        streamToken,
        quality: ladder[retryStep],
        forceRefresh: forceRefresh || retryStep > 0,
      );
    } on StreamLinkException catch (error) {
      final String msg = error.message.toLowerCase();
      final bool networkError =
          msg.contains('network') ||
          msg.contains('timed out') ||
          msg.contains('socket');
      throw OnlineMusicException(
        error.message,
        code: error.code,
        isNetworkError: networkError,
      );
    }
  }

  static List<AudioQualityMode> _qualityStepLadder(AudioQualityMode preferred) {
    return switch (preferred) {
      AudioQualityMode.high => const <AudioQualityMode>[
        AudioQualityMode.high,
        AudioQualityMode.balanced,
        AudioQualityMode.lowData,
      ],
      AudioQualityMode.balanced => const <AudioQualityMode>[
        AudioQualityMode.balanced,
        AudioQualityMode.lowData,
      ],
      AudioQualityMode.lowData => const <AudioQualityMode>[
        AudioQualityMode.lowData,
      ],
    };
  }

  @override
  Future<List<Uri>> resolveAudioCandidates(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final ResolvedAudioStream resolved = await resolvePlayableStream(
      encryptedMediaUrl,
      quality,
    );
    return <Uri>[resolved.streamUri];
  }

  @override
  Future<Uri> resolveAudioStream(
    String encryptedMediaUrl,
    AudioQualityMode quality, {
    String? sourceProvider,
  }) async {
    final ResolvedAudioStream resolved = await resolvePlayableStream(
      encryptedMediaUrl,
      quality,
    );
    return resolved.streamUri;
  }

  @override
  Future<List<OnlineTrackResult>> findAlternateSources(
    OnlineTrackResult seed, {
    Duration durationTolerance = const Duration(seconds: 15),
  }) async {
    final OnlineSearchPage page = await searchSongs(seed.title, limit: 15);
    return page.items
        .where((OnlineTrackResult candidate) {
          if (candidate.remoteId == seed.remoteId) {
            return false;
          }
          if (seed.durationMs != null && candidate.durationMs != null) {
            final int diff = (seed.durationMs! - candidate.durationMs!).abs();
            return diff <= durationTolerance.inMilliseconds;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  Future<PastedLinkResolution> resolvePastedLink(String rawUrl) async {
    final Uri? parsed = Uri.tryParse(rawUrl.trim());
    if (parsed == null ||
        !(parsed.scheme == 'http' || parsed.scheme == 'https') ||
        parsed.host.trim().isEmpty) {
      throw const OnlineMusicException(
        'Please enter a valid http/https link.',
        code: 'invalid_url',
      );
    }
    if (extractPlaylistId(parsed) != null) {
      return PastedPlaylistLink(await importPlaylist(parsed));
    }
    if (extractVideoId(parsed) != null) {
      return PastedSingleTrackLink(await resolveSingleVideo(parsed));
    }
    throw const OnlineMusicException(
      'Not a recognized YouTube video or playlist link.',
      code: 'unsupported_youtube_link',
    );
  }

  @override
  Future<List<String>> fetchAutocompleteSuggestions(String query) async {
    final String lower = query.trim().toLowerCase();
    if (lower.length < 2) {
      return const <String>[];
    }
    final List<String> matches = <String>[];
    final Set<String> seen = <String>{};
    for (final ({OnlineSearchPage page, DateTime expiresAt}) cached
        in _searchCache.values) {
      for (final OnlineTrackResult item in cached.page.items) {
        if (item.title.toLowerCase().contains(lower) &&
            seen.add(item.title.toLowerCase())) {
          matches.add(item.title);
          if (matches.length >= 6) {
            return List<String>.unmodifiable(matches);
          }
        }
      }
    }
    return List<String>.unmodifiable(matches);
  }

  @override
  void clearCache() {
    _searchCache.clear();
    _streamResolver.clearCache();
  }
}
