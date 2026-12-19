import '../../online_music/aggregated_music_provider.dart';
import '../../online_music/online_music_models.dart';
import '../../online_music/online_music_provider.dart';
import '../database/app_database.dart';
import '../database/library_repository.dart';
import 'audio_tag_parser.dart';

/// Looks up missing studio Title, Artist, Album, and cover artwork for messy
/// local/Drive MP3 files purely in memory and persists updated metadata in Drift.
class ArtworkTagFixerService {
  /// Creates an [ArtworkTagFixerService].
  const ArtworkTagFixerService({
    required LibraryRepository libraryRepository,
    required this.onlineMusic,
  }) : _libraryRepo = libraryRepository;

  final LibraryRepository _libraryRepo;
  final OnlineMusicProvider onlineMusic;

  /// Resolves clean studio metadata for [track] and saves it into Drift.
  ///
  /// Returns the updated [Track], or `null` if no better metadata match exists.
  Future<Track?> fixTrackMetadata(Track track) async {
    final ParsedAudioMetadata cleaned = AudioTagParser.parseFromFileName(
      track.title,
    );
    final String rawArtist = track.artist?.trim() ?? '';
    final String cleanQuery = <String>[
      cleaned.title,
      if (rawArtist.isNotEmpty)
        rawArtist
      else if (cleaned.artist != null)
        cleaned.artist!,
    ].join(' ').trim();

    if (cleanQuery.isEmpty) {
      return null;
    }

    OnlineTrackResult? bestMatch;
    final OnlineMusicProvider provider = onlineMusic;
    if (provider is AggregatedOnlineMusicProvider) {
      bestMatch = await provider.lookupLocalTrackMetadata(cleanQuery);
    } else {
      try {
        final OnlineSearchPage page = await provider.searchSongs(
          cleanQuery,
          limit: 5,
        );
        if (page.items.isNotEmpty) {
          bestMatch = page.items.first;
        }
      } catch (_) {}
    }

    if (bestMatch == null) {
      return null;
    }

    return _libraryRepo.updateTrackArtworkAndTags(
      trackId: track.id,
      title: bestMatch.title,
      artist: bestMatch.artist,
      album: bestMatch.album,
      artworkUrl: bestMatch.artworkUrl,
      markCustomTitle: true,
    );
  }
}
