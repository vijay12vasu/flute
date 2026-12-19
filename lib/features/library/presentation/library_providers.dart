import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../stream_links/stream_link_models.dart';

/// Filter chips available on the Library Vault screen.
enum LibraryFilterOption {
  allVault('All Vault'),
  driveSongs('Drive Songs'),
  pastedUrls('Pasted URLs'),
  favorites('Favorites');

  const LibraryFilterOption(this.label);

  /// User-visible chip label.
  final String label;
}

/// Sort modes available on the Library Vault screen.
enum LibrarySortOption {
  recentlyAdded('Recent'),
  alphabetical('A–Z'),
  mostPlayed('Most Played'),
  duration('Duration');

  const LibrarySortOption(this.label);

  /// Human-readable display label.
  final String label;
}

class LibrarySearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void setQuery(String query) {
    state = query;
  }
}

/// Current search filter text on the Library screen.
final NotifierProvider<LibrarySearchQueryNotifier, String>
librarySearchQueryProvider =
    NotifierProvider<LibrarySearchQueryNotifier, String>(
      LibrarySearchQueryNotifier.new,
    );

class LibraryFilterOptionNotifier extends Notifier<LibraryFilterOption> {
  @override
  LibraryFilterOption build() => LibraryFilterOption.allVault;

  void setFilterOption(LibraryFilterOption option) {
    state = option;
  }
}

/// Active category filter on the Library Vault screen.
final NotifierProvider<LibraryFilterOptionNotifier, LibraryFilterOption>
libraryFilterOptionProvider =
    NotifierProvider<LibraryFilterOptionNotifier, LibraryFilterOption>(
      LibraryFilterOptionNotifier.new,
    );

class LibrarySortOptionNotifier extends Notifier<LibrarySortOption> {
  @override
  LibrarySortOption build() => LibrarySortOption.recentlyAdded;

  void setSortOption(LibrarySortOption option) {
    state = option;
  }
}

/// Active sort mode on the Library screen.
final NotifierProvider<LibrarySortOptionNotifier, LibrarySortOption>
librarySortOptionProvider =
    NotifierProvider<LibrarySortOptionNotifier, LibrarySortOption>(
      LibrarySortOptionNotifier.new,
    );

class LibraryUploadProgressNotifier extends Notifier<MultiUploadProgress?> {
  @override
  MultiUploadProgress? build() => null;

  void setProgress(MultiUploadProgress? progress) {
    state = progress;
  }
}

/// Current multi-file upload progress, or `null` when idle.
final NotifierProvider<LibraryUploadProgressNotifier, MultiUploadProgress?>
libraryUploadProgressProvider =
    NotifierProvider<LibraryUploadProgressNotifier, MultiUploadProgress?>(
      LibraryUploadProgressNotifier.new,
    );

/// Watches Library Vault tracks (`inLibrary == true` — Google Drive + Pasted
/// URLs only) for a given `cloudAccountId`.
final libraryTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref.watch(libraryRepositoryProvider).watchTracksForAccount(accountId);
});

/// Watches ALL account tracks (Vault + playlist-only online tracks) for Home
/// recents and Search saved-state checks.
final allAccountTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref.watch(libraryRepositoryProvider).watchAllAccountTracks(accountId);
});

/// Watches a single track row by ID for live favorite / title updates.
final trackByIdProvider = StreamProvider.family<Track?, int>((
  Ref ref,
  int trackId,
) {
  return ref.watch(libraryRepositoryProvider).watchTrackById(trackId);
});

/// Filters by category chip + song title/artist and sorts Library Vault tracks
/// reactively.
final filteredLibraryTracksProvider =
    Provider.family<AsyncValue<List<Track>>, int>((Ref ref, int accountId) {
      final AsyncValue<List<Track>> rawTracks = ref.watch(
        libraryTracksProvider(accountId),
      );
      final String query = ref
          .watch(librarySearchQueryProvider)
          .trim()
          .toLowerCase();
      final LibraryFilterOption filterOption = ref.watch(
        libraryFilterOptionProvider,
      );
      final LibrarySortOption sortOption = ref.watch(librarySortOptionProvider);

      return rawTracks.whenData((List<Track> tracks) {
        final List<Track> filtered = tracks.where((Track track) {
          final bool matchesCategory = switch (filterOption) {
            LibraryFilterOption.allVault => true,
            LibraryFilterOption.driveSongs =>
              track.sourceType == TrackSourceTypes.cloud ||
                  track.sourceType == TrackSourceTypes.local,
            LibraryFilterOption.pastedUrls =>
              track.sourceType != TrackSourceTypes.cloud &&
                  track.sourceType != TrackSourceTypes.local,
            LibraryFilterOption.favorites => track.isFavorite,
          };
          if (!matchesCategory) {
            return false;
          }
          if (query.isEmpty) {
            return true;
          }
          final String artist = (track.artist ?? '').toLowerCase();
          return track.title.toLowerCase().contains(query) ||
              artist.contains(query);
        }).toList();

        filtered.sort((Track a, Track b) {
          return switch (sortOption) {
            LibrarySortOption.recentlyAdded => _compareRecentlyAdded(a, b),
            LibrarySortOption.alphabetical => a.title.toLowerCase().compareTo(
              b.title.toLowerCase(),
            ),
            LibrarySortOption.mostPlayed => _compareMostPlayed(a, b),
            LibrarySortOption.duration => _compareDuration(a, b),
          };
        });

        return List<Track>.unmodifiable(filtered);
      });
    });

int _compareRecentlyAdded(Track a, Track b) {
  final int timeCompare = b.addedAt.compareTo(a.addedAt);
  if (timeCompare != 0) {
    return timeCompare;
  }
  return b.id.compareTo(a.id);
}

int _compareMostPlayed(Track a, Track b) {
  final int playCompare = b.playCount.compareTo(a.playCount);
  if (playCompare != 0) {
    return playCompare;
  }
  return _compareRecentlyAdded(a, b);
}

int _compareDuration(Track a, Track b) {
  final int? da = a.durationMs;
  final int? db = b.durationMs;
  if (da == null && db != null) {
    return 1;
  }
  if (da != null && db == null) {
    return -1;
  }
  if (da != null && db != null && da != db) {
    return da.compareTo(db);
  }
  return a.title.toLowerCase().compareTo(b.title.toLowerCase());
}
