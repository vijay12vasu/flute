import 'package:flutter/foundation.dart';

/// Source filter chips kept internal to query routing.
enum OnlineSearchSourceFilter {
  all('All'),
  jiosaavn('JioSaavn'),
  youtube('YouTube');

  const OnlineSearchSourceFilter(this.label);

  /// Internal label.
  final String label;
}

/// Content-category filter chips displayed in Online Search (100% provider-agnostic).
enum OnlineSearchCategory {
  all('All'),
  songs('Songs'),
  artists('Artists'),
  albums('Albums');

  const OnlineSearchCategory(this.label);

  /// User-visible chip label.
  final String label;
}

/// Dynamic steering modes for Up-Next taste-based radio queues.
enum TasteRadioMood {
  sameArtist('Same Artist'),
  moreLikeThis('More Like This'),
  chillSwitch('Chill Switch');

  const TasteRadioMood(this.label);

  /// User-visible pill label in the Up Next queue bar.
  final String label;
}

/// Canonical online source provider keys persisted in Drift and `playlists.json`.
abstract final class OnlineSourceProviders {
  static const String jiosaavn = 'jiosaavn';
  static const String ytMusic = 'ytmusic';
  static const String newpipe = 'newpipe';
  static const String youtube = 'youtube';
  static const String deezer = 'deezer';
  static const String itunes = 'itunes';
  static const String audius = 'audius';
  static const String musicBrainz = 'musicbrainz';
  static const String directUrl = 'direct_url';

  /// Infers a clean provider ID for legacy rows where `sourceProvider` is null.
  static String normalize({
    String? explicitProvider,
    String? remoteFileId,
    String? sourceUrl,
  }) {
    final String clean = explicitProvider?.trim().toLowerCase() ?? '';
    if (clean.isNotEmpty) {
      return clean;
    }
    final String remote = remoteFileId?.trim().toLowerCase() ?? '';
    if (remote.startsWith('online:ytmusic:')) {
      return ytMusic;
    }
    if (remote.startsWith('online:newpipe:')) {
      return newpipe;
    }
    if (remote.startsWith('online:youtube:')) {
      return youtube;
    }
    if (remote.startsWith('online:deezer:')) {
      return deezer;
    }
    if (remote.startsWith('online:itunes:')) {
      return itunes;
    }
    if (remote.startsWith('online:audius:')) {
      return audius;
    }
    if (remote.startsWith('online:musicbrainz:')) {
      return musicBrainz;
    }
    if (remote.startsWith('online:direct_url:')) {
      return directUrl;
    }
    final String rawUrl = sourceUrl?.trim().toLowerCase() ?? '';
    if (rawUrl.startsWith('ytmusic::')) {
      return ytMusic;
    }
    if (rawUrl.startsWith('deezer::')) {
      return deezer;
    }
    if (rawUrl.startsWith('itunes::')) {
      return itunes;
    }
    if (rawUrl.startsWith('musicbrainz::')) {
      return musicBrainz;
    }
    if (rawUrl.contains('soundcloud.com') || rawUrl.contains('bandcamp.com')) {
      return newpipe;
    }
    if (rawUrl.contains('youtube.com') || rawUrl.contains('youtu.be')) {
      return youtube;
    }
    if (rawUrl.contains('audius.co')) {
      return audius;
    }
    if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
      return directUrl;
    }
    return jiosaavn;
  }

  /// Concise display pill label kept internal to tests/models only.
  static String displayLabel(String providerId) {
    return switch (providerId.trim().toLowerCase()) {
      youtube => 'YouTube',
      newpipe => 'Flute',
      ytMusic => 'Flute',
      deezer => 'Flute',
      musicBrainz => 'Flute',
      itunes => 'Global Catalog',
      audius => 'Audius',
      directUrl => 'Direct URL',
      _ => 'Flute',
    };
  }
}

/// Immutable song search result returned by an [OnlineMusicProvider].
///
/// Flute stores only lightweight song metadata and streams full audio online.
@immutable
class OnlineTrackResult {
  /// Creates an [OnlineTrackResult].
  const OnlineTrackResult({
    required this.providerId,
    required this.remoteId,
    required this.title,
    required this.encryptedMediaUrl,
    this.durationMs,
    this.supports320kbps = false,
    this.artist,
    this.album,
    this.artworkUrl,
    this.artistId,
    this.albumId,
    this.popularityRank,
    this.language,
  });

  /// Identifier of the online music source.
  final String providerId;

  /// Canonical alias for [providerId] matching Drift/playlists metadata naming.
  String get sourceProvider => providerId;

  /// Human-readable label (not displayed in Search/Player UI).
  String get sourceLabel => OnlineSourceProviders.displayLabel(providerId);

  /// Provider-scoped unique track ID.
  final String remoteId;

  /// Clean decoded song title.
  final String title;

  /// Encrypted token, canonical watch URL, internal bridge descriptor, or
  /// direct HTTPS audio URL passed to stream resolution.
  final String encryptedMediaUrl;

  /// Song duration in milliseconds if provided by the catalog.
  final int? durationMs;

  /// Whether the catalog indicates a 320 kbps stream variant exists.
  final bool supports320kbps;

  /// Optional display artist(s) or channel name.
  final String? artist;

  /// Optional movie or album name shown in Search results.
  final String? album;

  /// Optional HTTPS cover artwork URL shown for online songs.
  final String? artworkUrl;

  /// Optional provider-scoped artist identifier for drill-down lookups.
  final String? artistId;

  /// Optional provider-scoped album identifier for drill-down lookups.
  final String? albumId;

  /// Optional catalog popularity score/rank used internally for relevance sorting.
  final int? popularityRank;

  /// Optional catalog language tag (e.g. `'tamil'`, `'hindi'`, `'english'`).
  final String? language;

  /// Concise `Artist • Album` subtitle for Search result rows, or `null`.
  String? get searchSubtitle {
    final String cleanArtist = artist?.trim() ?? '';
    final String cleanAlbum = album?.trim() ?? '';
    if (cleanArtist.isNotEmpty && cleanAlbum.isNotEmpty) {
      return '$cleanArtist • $cleanAlbum';
    }
    if (cleanArtist.isNotEmpty) {
      return cleanArtist;
    }
    if (cleanAlbum.isNotEmpty) {
      return cleanAlbum;
    }
    return null;
  }

  /// Returns a copy with selectively updated metadata fields.
  OnlineTrackResult copyWith({
    String? providerId,
    String? remoteId,
    String? title,
    String? encryptedMediaUrl,
    int? durationMs,
    bool? supports320kbps,
    String? artist,
    String? album,
    String? artworkUrl,
    String? artistId,
    String? albumId,
    int? popularityRank,
    String? language,
  }) {
    return OnlineTrackResult(
      providerId: providerId ?? this.providerId,
      remoteId: remoteId ?? this.remoteId,
      title: title ?? this.title,
      encryptedMediaUrl: encryptedMediaUrl ?? this.encryptedMediaUrl,
      durationMs: durationMs ?? this.durationMs,
      supports320kbps: supports320kbps ?? this.supports320kbps,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      artworkUrl: artworkUrl ?? this.artworkUrl,
      artistId: artistId ?? this.artistId,
      albumId: albumId ?? this.albumId,
      popularityRank: popularityRank ?? this.popularityRank,
      language: language ?? this.language,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is OnlineTrackResult &&
        other.providerId == providerId &&
        other.remoteId == remoteId &&
        other.title == title &&
        other.encryptedMediaUrl == encryptedMediaUrl &&
        other.durationMs == durationMs &&
        other.supports320kbps == supports320kbps &&
        other.artist == artist &&
        other.album == album &&
        other.artworkUrl == artworkUrl;
  }

  @override
  int get hashCode => Object.hash(
    providerId,
    remoteId,
    title,
    encryptedMediaUrl,
    durationMs,
    supports320kbps,
    artist,
    album,
    artworkUrl,
  );
}

/// Highlighted artist card surfaced under Search -> All / Artists.
@immutable
class OnlineArtistHighlight {
  /// Creates an [OnlineArtistHighlight].
  const OnlineArtistHighlight({
    required this.name,
    this.artworkUrl,
    this.trackCount = 0,
    this.artistId,
  });

  final String name;
  final String? artworkUrl;
  final int trackCount;
  final String? artistId;
}

/// Highlighted album/soundtrack card surfaced under Search -> All / Albums.
@immutable
class OnlineAlbumHighlight {
  /// Creates an [OnlineAlbumHighlight].
  const OnlineAlbumHighlight({
    required this.title,
    this.artist,
    this.artworkUrl,
    this.trackCount = 0,
    this.albumId,
  });

  final String title;
  final String? artist;
  final String? artworkUrl;
  final int trackCount;
  final String? albumId;
}

/// Live suggestion result combining text predictions with optional spell fix.
@immutable
class OnlineSuggestionBundle {
  /// Creates an [OnlineSuggestionBundle].
  const OnlineSuggestionBundle({
    this.suggestions = const <String>[],
    this.correctedQuery,
  });

  static const OnlineSuggestionBundle empty = OnlineSuggestionBundle();

  final List<String> suggestions;
  final String? correctedQuery;
}

/// Paginated response returned by `OnlineMusicProvider.searchSongs`.
@immutable
class OnlineSearchPage {
  /// Creates an [OnlineSearchPage].
  const OnlineSearchPage({
    required this.items,
    required this.page,
    required this.hasMore,
    required this.total,
    this.isPartial = false,
    this.correctedQuery,
    this.artists = const <OnlineArtistHighlight>[],
    this.albums = const <OnlineAlbumHighlight>[],
    this.serversUnreachable = false,
  });

  final List<OnlineTrackResult> items;
  final int page;
  final bool hasMore;
  final int total;

  /// True when fast providers have streamed initial results while slower
  /// catalogs are still finishing in the background.
  final bool isPartial;

  /// Optional `"Did you mean..."` spell-correction query detected during search.
  final String? correctedQuery;

  /// Derived artist cards matching the current search.
  final List<OnlineArtistHighlight> artists;

  /// Derived album cards matching the current search.
  final List<OnlineAlbumHighlight> albums;

  /// True when every music catalog was unreachable / timed out.
  final bool serversUnreachable;
}

/// Extracted playlist title + music tracks imported from a pasted playlist URL.
@immutable
class OnlinePlaylistImportResult {
  /// Creates an [OnlinePlaylistImportResult].
  const OnlinePlaylistImportResult({
    required this.playlistTitle,
    required this.tracks,
    required this.sourceUrl,
  });

  final String playlistTitle;
  final List<OnlineTrackResult> tracks;
  final String sourceUrl;
}

/// Result returned when resolving a user-pasted link in Search.
sealed class PastedLinkResolution {
  const PastedLinkResolution();
}

/// Single playable track parsed from a YouTube video URL or direct HTTPS audio URL.
final class PastedSingleTrackLink extends PastedLinkResolution {
  const PastedSingleTrackLink(this.track);

  final OnlineTrackResult track;
}

/// Multi-track playlist imported from a YouTube playlist URL.
final class PastedPlaylistLink extends PastedLinkResolution {
  const PastedPlaylistLink(this.playlist);

  final OnlinePlaylistImportResult playlist;
}

/// Domain exception raised when online catalog search or URL resolution fails.
class OnlineMusicException implements Exception {
  /// Creates an [OnlineMusicException].
  const OnlineMusicException(
    this.message, {
    this.code,
    this.isNetworkError = false,
  });

  final String message;
  final String? code;
  final bool isNetworkError;

  @override
  String toString() =>
      'OnlineMusicException(code: $code, isNetworkError: $isNetworkError, message: $message)';
}
