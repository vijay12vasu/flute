import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../cloud_providers/cloud_models.dart';
import '../core/database/app_database.dart';
import '../online_music/online_music_models.dart';
import '../stream_links/stream_link_models.dart';

/// Immutable audio queue item used across `lib/audio/` without exposing SQLite
/// or concrete cloud SDK types to the playback engine.
@immutable
class PlayableTrack {
  /// Creates a [PlayableTrack].
  const PlayableTrack({
    required this.trackId,
    required this.cloudType,
    required this.remoteFileId,
    required this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.mimeType,
    this.sourceType = TrackSourceTypes.cloud,
    this.sourceProvider,
    this.sourceUrl,
    this.artworkUrl,
    this.excludedFromTaste = false,
    this.lyricsOffsetMs = 0,
    this.playCount = 0,
    this.language,
  });

  /// Converts a Drift [Track] metadata row into a [PlayableTrack].
  factory PlayableTrack.fromTrack(Track track) {
    return PlayableTrack(
      trackId: track.id,
      cloudType: track.cloudType,
      remoteFileId: track.remoteFileId,
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationMs: track.durationMs,
      mimeType: track.mimeType,
      sourceType: track.sourceType,
      sourceProvider: track.sourceType == TrackSourceTypes.online
          ? OnlineSourceProviders.normalize(
              explicitProvider: track.sourceProvider,
              remoteFileId: track.remoteFileId,
              sourceUrl: track.sourceUrl,
            )
          : track.sourceProvider,
      sourceUrl: track.sourceUrl,
      artworkUrl: track.artworkUrl,
      excludedFromTaste: track.excludedFromTaste,
      lyricsOffsetMs: track.lyricsOffsetMs,
      playCount: track.playCount,
    );
  }

  final int trackId;
  final CloudProviderType cloudType;
  final String remoteFileId;
  final String title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final String? mimeType;
  final String sourceType;
  final String? sourceProvider;
  final String? sourceUrl;
  final String? artworkUrl;
  final bool excludedFromTaste;
  final int lyricsOffsetMs;
  final int playCount;
  final String? language;

  /// Identifies both the library row and its exact playback source. Metadata
  /// such as the title may change without changing the audio identity.
  String get playbackKey => jsonEncode(<Object?>[
    trackId,
    cloudType.storageKey,
    sourceType,
    sourceType == TrackSourceTypes.online ? effectiveSourceProvider : null,
    remoteFileId,
    sourceUrl,
  ]);

  /// Stable ID exposed to the media session for this queue item.
  String get mediaId =>
      '$trackId:${cloudType.storageKey}:$sourceType:$remoteFileId';

  /// Canonical online provider ID (`'jiosaavn'`, `'youtube'`, `'direct_url'`).
  String get effectiveSourceProvider => OnlineSourceProviders.normalize(
    explicitProvider: sourceProvider,
    remoteFileId: remoteFileId,
    sourceUrl: sourceUrl,
  );

  /// Whether this track streams from an external share link (e.g. YouTube)
  /// rather than an isolated cloud storage folder.
  bool get isStreamLink => sourceType != TrackSourceTypes.cloud;

  /// Track duration if known, or `null`.
  Duration? get duration =>
      durationMs == null ? null : Duration(milliseconds: durationMs!);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is PlayableTrack &&
        other.trackId == trackId &&
        other.cloudType == cloudType &&
        other.remoteFileId == remoteFileId &&
        other.title == title &&
        other.artist == artist &&
        other.album == album &&
        other.durationMs == durationMs &&
        other.mimeType == mimeType &&
        other.sourceType == sourceType &&
        other.sourceProvider == sourceProvider &&
        other.sourceUrl == sourceUrl &&
        other.artworkUrl == artworkUrl &&
        other.excludedFromTaste == excludedFromTaste &&
        other.lyricsOffsetMs == lyricsOffsetMs &&
        other.playCount == playCount;
  }

  @override
  int get hashCode => Object.hash(
    trackId,
    cloudType,
    remoteFileId,
    title,
    artist,
    album,
    durationMs,
    mimeType,
    sourceType,
    sourceProvider,
    sourceUrl,
    artworkUrl,
    excludedFromTaste,
    lyricsOffsetMs,
    playCount,
  );
}
