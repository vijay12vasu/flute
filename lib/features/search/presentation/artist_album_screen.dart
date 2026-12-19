import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/shimmer_skeleton.dart';
import '../../../online_music/online_music.dart';
import '../../playlists/presentation/playlist_providers.dart';
import 'search_providers.dart';

/// Displays an Artist's or Album's curated catalog in OLED matte style with
/// Play All, Shuffle, shimmer placeholders, and strict playlist-only saving
/// (`inLibrary: false`).
class ArtistAlbumScreen extends ConsumerStatefulWidget {
  /// Creates an [ArtistAlbumScreen].
  const ArtistAlbumScreen({
    super.key,
    required this.account,
    required this.title,
    required this.isAlbum,
    this.artistName,
    this.entityId,
    this.heroArtworkUrl,
  });

  final CloudAccount account;
  final String title;
  final bool isAlbum;
  final String? artistName;
  final String? entityId;
  final String? heroArtworkUrl;

  @override
  ConsumerState<ArtistAlbumScreen> createState() => _ArtistAlbumScreenState();
}

class _ArtistAlbumScreenState extends ConsumerState<ArtistAlbumScreen> {
  late Future<List<OnlineTrackResult>> _catalogFuture;

  @override
  void initState() {
    super.initState();
    _catalogFuture = _loadCatalog();
  }

  Future<List<OnlineTrackResult>> _loadCatalog() async {
    final OnlineMusicProvider provider = ref.read(onlineMusicProvider);
    if (provider is AggregatedOnlineMusicProvider) {
      return widget.isAlbum
          ? provider.fetchAlbumCatalog(
              widget.title,
              albumId: widget.entityId,
              artistName: widget.artistName,
            )
          : provider.fetchArtistCatalog(
              widget.title,
              artistId: widget.entityId,
            );
    }

    final String q = widget.isAlbum && (widget.artistName?.isNotEmpty ?? false)
        ? '${widget.title} ${widget.artistName}'
        : widget.title;
    final OnlineSearchPage fallback = await provider.searchSongs(q, limit: 25);
    return fallback.items;
  }

  Future<Track> _saveForPlaylist(OnlineTrackResult item) async {
    final Track saved = await ref
        .read(libraryRepositoryProvider)
        .addOnlineTrack(
          cloudAccountId: widget.account.id,
          cloudType: widget.account.cloudType,
          track: item,
          inLibrary: false,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    return saved;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? currentRemoteFileId = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack?.remoteFileId),
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: SafeArea(
          child: FutureBuilder<List<OnlineTrackResult>>(
            future: _catalogFuture,
            builder:
                (
                  BuildContext context,
                  AsyncSnapshot<List<OnlineTrackResult>> snap,
                ) {
                  final List<OnlineTrackResult> items =
                      snap.data ?? const <OnlineTrackResult>[];
                  final List<PlayableTrack> queue = items
                      .map(
                        (OnlineTrackResult r) => onlineResultToPlayableTrack(
                          r,
                          cloudType: widget.account.cloudType,
                        ),
                      )
                      .toList(growable: false);
                  final String? heroArt =
                      widget.heroArtworkUrl ??
                      (items.isNotEmpty ? items.first.artworkUrl : null);

                  return CustomScrollView(
                    slivers: <Widget>[
                      SliverAppBar(
                        pinned: true,
                        expandedHeight: 252,
                        backgroundColor: theme.scaffoldBackgroundColor,
                        title: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        flexibleSpace: FlexibleSpaceBar(
                          collapseMode: CollapseMode.parallax,
                          background: _ArtistAlbumHero(
                            artworkUrl: heroArt,
                            title: widget.title,
                            isAlbum: widget.isAlbum,
                            artistName: widget.artistName,
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                          child: Text(
                            'Top Tracks',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                      ),
                      if (queue.isNotEmpty)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          sliver: SliverToBoxAdapter(
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: AuroraAccentButton(
                                    label: 'Play All',
                                    icon: Icons.play_arrow_rounded,
                                    onPressed: () {
                                      HapticFeedback.selectionClick();
                                      ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .playTracks(queue);
                                    },
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: SizedBox(
                                    height: 48,
                                    child: OutlinedButton.icon(
                                      icon: const Icon(Icons.shuffle_rounded),
                                      label: const Text('Shuffle'),
                                      onPressed: () async {
                                        HapticFeedback.selectionClick();
                                        final PlaybackController
                                        ctrl = ref.read(
                                          playbackControllerProvider.notifier,
                                        );
                                        if (!ref
                                            .read(playbackControllerProvider)
                                            .shuffleEnabled) {
                                          await ctrl.toggleShuffle();
                                        }
                                        await ctrl.playTracks(queue);
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (snap.connectionState == ConnectionState.waiting)
                        const SliverToBoxAdapter(child: TrackRowSkeletonList())
                      else if (snap.hasError)
                        SliverPadding(
                          padding: const EdgeInsets.all(20),
                          sliver: SliverToBoxAdapter(
                            child: Text(
                              'Could not load ${widget.isAlbum ? 'album' : 'artist'} tracks.',
                              style: const TextStyle(
                                color: AuroraColors.mutedSlate,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      else if (items.isEmpty)
                        const SliverPadding(
                          padding: EdgeInsets.all(24),
                          sliver: SliverToBoxAdapter(
                            child: Center(
                              child: Text(
                                'No songs found.',
                                style: TextStyle(
                                  color: AuroraColors.mutedSlate,
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                          sliver: SliverList.builder(
                            addAutomaticKeepAlives: false,
                            itemCount: items.length,
                            itemBuilder: (BuildContext context, int index) {
                              final OnlineTrackResult item = items[index];
                              final String remoteId =
                                  LibraryRepository.onlineRemoteFileId(item);
                              final bool isCurrent =
                                  currentRemoteFileId == remoteId;
                              return RepaintBoundary(
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    ref
                                        .read(
                                          playbackControllerProvider.notifier,
                                        )
                                        .playTracks(queue, startIndex: index);
                                  },
                                  leading: OnlineTrackArtwork(
                                    artworkUrl: item.artworkUrl,
                                    size: 48,
                                    borderRadius: 10,
                                  ),
                                  title: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isCurrent
                                          ? theme.colorScheme.primary
                                          : theme.colorScheme.onSurface,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  subtitle: Text(
                                    item.searchSubtitle ??
                                        formatTrackDuration(
                                          item.durationMs == null
                                              ? null
                                              : Duration(
                                                  milliseconds:
                                                      item.durationMs!,
                                                ),
                                        ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                  trailing: IconButton(
                                    tooltip: 'Add to Playlist',
                                    icon: Icon(
                                      Icons.playlist_add_rounded,
                                      color: theme.colorScheme.primary,
                                    ),
                                    onPressed: () async {
                                      final Track saved =
                                          await _saveForPlaylist(item);
                                      if (context.mounted) {
                                        await showAddToPlaylistSheet(
                                          context,
                                          ref,
                                          tracks: <Track>[saved],
                                          cloudType: widget.account.cloudType,
                                        );
                                      }
                                    },
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      if (!widget.isAlbum && items.isNotEmpty)
                        SliverToBoxAdapter(
                          child: _ArtistAlbumReleases(
                            items: items,
                            account: widget.account,
                            artistName: widget.title,
                          ),
                        ),
                    ],
                  );
                },
          ),
        ),
      ),
    );
  }
}

class _ArtistAlbumHero extends StatelessWidget {
  const _ArtistAlbumHero({
    required this.artworkUrl,
    required this.title,
    required this.isAlbum,
    required this.artistName,
  });

  final String? artworkUrl;
  final String title;
  final bool isAlbum;
  final String? artistName;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Size size = MediaQuery.sizeOf(context);
    final int cacheWidth = (size.width * 2).round();
    final int cacheHeight = (252 * MediaQuery.devicePixelRatioOf(context) * 2)
        .round();
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (artworkUrl?.trim().isNotEmpty ?? false)
          Image.network(
            artworkUrl!,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            cacheHeight: cacheHeight,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, _, _) => ColoredBox(
              color: theme.colorScheme.surface,
              child: const SizedBox.expand(),
            ),
          )
        else
          ColoredBox(color: theme.colorScheme.surface),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: <Color>[
                theme.scaffoldBackgroundColor,
                theme.scaffoldBackgroundColor.withValues(alpha: 0.0),
              ],
              stops: const <double>[0, 0.56],
            ),
          ),
        ),
        Positioned(
          left: 20,
          right: 20,
          bottom: 32,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                isAlbum ? 'ALBUM' : 'ARTIST',
                style: TextStyle(
                  color: theme.colorScheme.primary,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.headlineMedium,
              ),
              if (isAlbum && (artistName?.isNotEmpty ?? false))
                Text(
                  artistName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ArtistAlbumReleases extends StatelessWidget {
  const _ArtistAlbumReleases({
    required this.items,
    required this.account,
    required this.artistName,
  });

  final List<OnlineTrackResult> items;
  final CloudAccount account;
  final String artistName;

  @override
  Widget build(BuildContext context) {
    final Map<String, OnlineTrackResult> albums = <String, OnlineTrackResult>{};
    for (final OnlineTrackResult item in items) {
      final String album = item.album?.trim() ?? '';
      if (album.isNotEmpty) albums.putIfAbsent(album, () => item);
    }
    if (albums.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Albums / Releases',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 154,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: albums.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (BuildContext context, int index) {
                final MapEntry<String, OnlineTrackResult> album = albums.entries
                    .elementAt(index);
                return SizedBox(
                  width: 112,
                  child: InkWell(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ArtistAlbumScreen(
                          account: account,
                          title: album.key,
                          artistName: artistName,
                          isAlbum: true,
                          heroArtworkUrl: album.value.artworkUrl,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        OnlineTrackArtwork(
                          artworkUrl: album.value.artworkUrl,
                          size: 112,
                          borderRadius: 8,
                          cacheSize: 224,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          album.key,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
