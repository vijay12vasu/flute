import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../player/presentation/mini_player_bar.dart';
import 'playlist_providers.dart';

/// Built-in automatic smart playlist categories.
enum SmartPlaylistType {
  favorites('Favorites', FluteIcons.heartFill),
  recentlyPlayed('Recently Played', FluteIcons.history),
  mostPlayed('Most Played', FluteIcons.fire);

  const SmartPlaylistType(this.title, this.icon);

  final String title;
  final IconData icon;
}

/// Detail screen for automatic smart playlists (`Favorites`,
/// `Recently Played`, `Most Played`) with Spotify-style collapsing
/// dominant-color gradient header, Liked Songs keyword/artist filter ->
/// **"Save as Playlist"**, and docked [MiniPlayerBar].
class SmartPlaylistDetailScreen extends ConsumerStatefulWidget {
  /// Creates a [SmartPlaylistDetailScreen].
  const SmartPlaylistDetailScreen({
    super.key,
    required this.type,
    required this.account,
  });

  final SmartPlaylistType type;
  final CloudAccount account;

  @override
  ConsumerState<SmartPlaylistDetailScreen> createState() =>
      _SmartPlaylistDetailScreenState();
}

class _SmartPlaylistDetailScreenState
    extends ConsumerState<SmartPlaylistDetailScreen> {
  final TextEditingController _filterCtrl = TextEditingController();
  String _filterQuery = '';

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveFilteredAsPlaylist(List<Track> matching) async {
    if (matching.isEmpty) {
      return;
    }
    final String suggested = _filterQuery.trim().isNotEmpty
        ? 'Liked • ${_filterQuery.trim()}'
        : 'Liked Songs Snapshot';
    final String? name = await showPlaylistNameDialog(
      context,
      title: 'Save Filtered as Playlist',
      confirmLabel: 'Create Playlist',
      initialName: suggested,
    );
    if (name == null || !mounted) {
      return;
    }
    await ref
        .read(playlistRepositoryProvider)
        .createPlaylistWithTracks(
          name: name,
          tracks: matching,
          cloudType: widget.account.cloudType,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (mounted) {
      showTopFloatingPill(
        context,
        message: 'Saved ${matching.length} songs to "$name"',
        icon: FluteIcons.checklist,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final SmartPlaylistType type = widget.type;
    final CloudAccount account = widget.account;
    final AsyncValue<List<Track>> tracksAsync = switch (type) {
      SmartPlaylistType.favorites => ref.watch(
        favoriteTracksProvider(account.id),
      ),
      SmartPlaylistType.recentlyPlayed => ref.watch(
        recentlyPlayedTracksProvider(account.id),
      ),
      SmartPlaylistType.mostPlayed => ref.watch(
        mostPlayedTracksProvider(account.id),
      ),
    };
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    final int? playingTrackId = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack?.trackId),
    );
    final Color canvasColor = Theme.of(context).scaffoldBackgroundColor;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: tracksAsync.when(
          loading: () => const Center(
            child: CircularProgressIndicator(
              color: AuroraColors.electricMintCyan,
            ),
          ),
          error: (Object err, _) => Center(
            child: Text(
              'Could not load ${type.title}: $err',
              style: const TextStyle(color: AuroraColors.errorCoral),
            ),
          ),
          data: (List<Track> rawTracks) {
            final String q = _filterQuery.trim().toLowerCase();
            final List<Track> tracks =
                (type == SmartPlaylistType.favorites && q.isNotEmpty)
                ? rawTracks
                      .where((Track t) {
                        return t.title.toLowerCase().contains(q) ||
                            (t.artist ?? '').toLowerCase().contains(q) ||
                            (t.album ?? '').toLowerCase().contains(q);
                      })
                      .toList(growable: false)
                : rawTracks;
            final String? firstCover = tracks
                .map((Track t) => t.artworkUrl?.trim() ?? '')
                .where((String u) => u.isNotEmpty)
                .firstOrNull;
            final Color dominantAccent =
                ref.watch(artworkAccentColorProvider(firstCover)).value ??
                AuroraColors.electricMintCyan;
            final int totalMs = tracks.fold<int>(
              0,
              (int sum, Track t) => sum + (t.durationMs ?? 0),
            );
            final String durationSummary = totalMs > 0
                ? formatTrackDuration(Duration(milliseconds: totalMs))
                : '0:00';

            final bool isPlaybackPlaying = ref.watch(
              playbackControllerProvider.select((s) => s.isPlaying),
            );
            final String? activeQueueContextId = ref.watch(
              playbackControllerProvider.select((s) => s.activeQueueContextId),
            );
            final String? currentTrackRemoteId = ref.watch(
              playbackControllerProvider.select(
                (s) => s.currentTrack?.remoteFileId,
              ),
            );
            final String smartKey = 'smart:${widget.type.name}';
            final SmartResumeEntry? smartSaved = ref.watch(
              smartPlaylistResumeProvider.select((m) => m[smartKey]),
            );
            final bool isThisSmartActive =
                activeQueueContextId == smartKey && playingTrackId != null;
            final String? savedId = smartSaved?.trackRemoteFileId;
            final int savedPosMs = smartSaved?.positionMs ?? 0;
            final int resumeIndex = (savedId == null || savedId.isEmpty)
                ? -1
                : tracks.indexWhere(
                    (Track t) =>
                        t.remoteFileId == savedId || t.id.toString() == savedId,
                  );
            final bool isPausedCurrentQueue =
                isThisSmartActive && !isPlaybackPlaying;
            final bool hasMeaningfulSavedResume =
                resumeIndex >= 0 && (resumeIndex > 0 || savedPosMs >= 3000);
            final String primaryButtonLabel =
                (isThisSmartActive && isPlaybackPlaying)
                ? 'Pause'
                : ((isPausedCurrentQueue || hasMeaningfulSavedResume)
                      ? 'Resume'
                      : 'Play All');
            final double bottomSafePadding = MediaQuery.paddingOf(context)
                .bottom;
            final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
            final double listBottomPadding =
                bottomSafePadding +
                bottomInset +
                (playingTrackId != null ? 92 : 24);

            return Stack(
              children: <Widget>[
                NestedScrollView(
                  headerSliverBuilder: (BuildContext context, _) {
                    return <Widget>[
                      SliverAppBar(
                        pinned: true,
                        expandedHeight: 236,
                        elevation: 0,
                        scrolledUnderElevation: 0,
                        backgroundColor: Colors.transparent,
                        leadingWidth: 62,
                        leading: Center(
                          child: AuroraIconCapsule(
                            tooltip: 'Back',
                            icon: FluteIcons.back,
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ),
                        title: Text(type.title),
                        flexibleSpace: FlexibleSpaceBar(
                          collapseMode: CollapseMode.parallax,
                          background: ClipRect(
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: <Color>[
                                    dominantAccent.withValues(alpha: 0.34),
                                    dominantAccent.withValues(alpha: 0.12),
                                    canvasColor,
                                  ],
                                  stops: const <double>[0.0, 0.62, 1.0],
                                ),
                              ),
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                kToolbarHeight + 12,
                                20,
                                10,
                              ),
                              child: SingleChildScrollView(
                                physics: const NeverScrollableScrollPhysics(),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    OnlineTrackArtwork(
                                      artworkUrl: firstCover,
                                      size: 96,
                                      borderRadius: 14,
                                      cacheSize: 192,
                                      fallbackChild: Container(
                                        width: 96,
                                        height: 96,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            14,
                                          ),
                                          color: Theme.of(context)
                                              .colorScheme
                                              .surface,
                                        ),
                                        child: Icon(
                                          type.icon,
                                          size: 40,
                                          color: AuroraColors.electricMintCyan,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      type.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AuroraColors.crispLight,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 19,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'} • $durationSummary',
                                      style: const TextStyle(
                                        color: AuroraColors.mutedSlate,
                                        fontSize: 12,
                                        fontFeatures: tabularNumericFeatures,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: AuroraAccentButton(
                                  label: primaryButtonLabel,
                                  icon: isThisSmartActive && isPlaybackPlaying
                                      ? FluteIcons.pause
                                      : FluteIcons.play,
                                  onPressed: tracks.isEmpty
                                      ? null
                                      : () {
                                          if (isThisSmartActive &&
                                              isPlaybackPlaying) {
                                            playback.pause();
                                            return;
                                          }
                                          if (isPausedCurrentQueue &&
                                              (savedId == null ||
                                                  currentTrackRemoteId ==
                                                      savedId ||
                                                  resumeIndex < 0)) {
                                            playback.play();
                                            return;
                                          }
                                          final int startIdx =
                                              hasMeaningfulSavedResume
                                              ? resumeIndex
                                              : 0;
                                          final Duration initialPos =
                                              (hasMeaningfulSavedResume &&
                                                  savedPosMs > 0)
                                              ? Duration(
                                                  milliseconds: savedPosMs,
                                                )
                                              : Duration.zero;
                                          playback.playDriftTracks(
                                            tracks,
                                            startIndex: startIdx,
                                            initialPosition: initialPos,
                                            queueContextId: smartKey,
                                            isUserSelectedTrack: true,
                                          );
                                        },
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Consumer(
                                  builder: (_, WidgetRef sRef, _) {
                                    final bool shuffleOn = sRef.watch(
                                      playbackControllerProvider.select(
                                        (s) => s.shuffleEnabled,
                                      ),
                                    );
                                    return AuroraGlassButton(
                                      label: shuffleOn ? 'Shuffled' : 'Shuffle',
                                      icon: FluteIcons.shuffle,
                                      isActive: shuffleOn,
                                      onPressed: tracks.isEmpty
                                          ? null
                                          : () => playback.toggleShuffle(),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (type == SmartPlaylistType.favorites &&
                          rawTracks.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .surface
                                              .withValues(alpha: 0.78),
                                          borderRadius: BorderRadius.circular(
                                            16,
                                          ),
                                          border: Border.all(
                                            color: Colors.white.withValues(
                                              alpha: 0.16,
                                            ),
                                            width: 0.85,
                                          ),
                                        ),
                                        child: TextField(
                                          controller: _filterCtrl,
                                          onChanged: (String v) =>
                                              setState(() => _filterQuery = v),
                                          decoration: InputDecoration(
                                            hintText:
                                                'Find in ${type.title}...',
                                            filled: false,
                                            border: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            focusedBorder: InputBorder.none,
                                            prefixIcon: const Icon(
                                              FluteIcons.search,
                                              size: 18,
                                              color: AuroraColors.coolGrey,
                                            ),
                                            suffixIcon: _filterQuery.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip: 'Clear favorites filter',
                                                    icon: const Icon(
                                                      FluteIcons.close,
                                                      size: 18,
                                                      color:
                                                          AuroraColors.coolGrey,
                                                    ),
                                                    onPressed: () {
                                                      _filterCtrl.clear();
                                                      setState(
                                                        () => _filterQuery = '',
                                                      );
                                                    },
                                                  ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 14,
                                                  vertical: 11,
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (tracks.isNotEmpty) ...<Widget>[
                                      const SizedBox(width: 8),
                                      AuroraGlassPill(
                                        icon: FluteIcons.playlistAdd,
                                        label: 'Save Playlist',
                                        accentColor:
                                            AuroraColors.electricMintCyan,
                                        onTap: () =>
                                            _saveFilteredAsPlaylist(tracks),
                                      ),
                                    ],
                                  ],
                                ),
                                if (q.isNotEmpty) ...<Widget>[
                                  const SizedBox(height: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: dominantAccent.withValues(
                                        alpha: 0.22,
                                      ),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: Colors.white.withValues(
                                          alpha: 0.12,
                                        ),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      '${tracks.length} ${tracks.length == 1 ? 'match' : 'matches'}',
                                      style: const TextStyle(
                                        color: AuroraColors.studioWhite,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: tabularNumericFeatures,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ];
                  },
                  body: tracks.isEmpty
                      ? Center(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              24,
                              24,
                              24,
                              listBottomPadding,
                            ),
                            child: AuroraGlassCard(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    q.isNotEmpty
                                        ? FluteIcons.search
                                        : type.icon,
                                    size: 40,
                                    color: AuroraColors.electricMintCyan,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    q.isNotEmpty
                                        ? 'No songs match "$_filterQuery"'
                                        : 'No songs in ${type.title} yet',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: AuroraColors.crispLight,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                    ),
                                  ),
                                  if (q.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 12),
                                    AuroraGlassButton(
                                      compact: true,
                                      expand: false,
                                      label: 'Clear search',
                                      onPressed: () {
                                        _filterCtrl.clear();
                                        setState(() => _filterQuery = '');
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: EdgeInsets.fromLTRB(
                            16,
                            4,
                            16,
                            listBottomPadding,
                          ),
                          itemCount: tracks.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 4),
                          itemBuilder: (BuildContext context, int index) {
                            final Track track = tracks[index];
                            final bool isOnline =
                                track.sourceType == TrackSourceTypes.online;
                            final bool isCurrentTrack =
                                playingTrackId == track.id;
                            final String? artist = isOnline
                                ? track.artist?.trim()
                                : null;

                            return RepaintBoundary(
                              key: ValueKey<int>(track.id),
                              child: AuroraTrackSwipeRow(
                                dismissKey: ValueKey<String>(
                                  'smart-dismiss-${track.id}',
                                ),
                                rightLabel: 'Play Next',
                                rightIcon: FluteIcons.playlist,
                                leftLabel: 'Add to Playlist',
                                leftIcon: FluteIcons.playlistAdd,
                                onSwipeRight: () async {
                                  await playback.playNext(
                                    PlayableTrack.fromTrack(track),
                                  );
                                  if (context.mounted) {
                                    showTopFloatingPill(
                                      context,
                                      message: 'Playing "${track.title}" next',
                                      icon: FluteIcons.playlist,
                                    );
                                  }
                                },
                                onSwipeLeft: () => showAddToPlaylistSheet(
                                  context,
                                  ref,
                                  tracks: <Track>[track],
                                  cloudType: account.cloudType,
                                ),
                                child: AuroraSpringPressable(
                                  child: Material(
                                    color: isCurrentTrack
                                        ? Theme.of(context).colorScheme.surface
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(14),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        playback.playDriftTracks(
                                          rawTracks,
                                          startIndex: rawTracks.indexWhere(
                                            (Track t) => t.id == track.id,
                                          ),
                                          expectedTrackId: track.id,
                                          queueContextId: smartKey,
                                          isUserSelectedTrack: true,
                                        );
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 9,
                                        ),
                                        child: Row(
                                          children: <Widget>[
                                            if (isOnline)
                                              OnlineTrackArtwork(
                                                artworkUrl: track.artworkUrl,
                                                size: 46,
                                                borderRadius: 10,
                                              )
                                            else
                                              Container(
                                                width: 46,
                                                height: 46,
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .surface,
                                                ),
                                                child: Icon(
                                                  isCurrentTrack
                                                      ? Icons.graphic_eq_rounded
                                                      : (type ==
                                                                SmartPlaylistType
                                                                    .favorites
                                                            ? Icons
                                                                  .favorite_rounded
                                                            : Icons
                                                                  .music_note_rounded),
                                                  color:
                                                      isCurrentTrack ||
                                                          type ==
                                                              SmartPlaylistType
                                                                  .favorites
                                                      ? AuroraColors
                                                            .electricMintCyan
                                                      : AuroraColors.mutedSlate,
                                                  size: 20,
                                                ),
                                              ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: <Widget>[
                                                  Text(
                                                    track.title,
                                                    maxLines: 2,
                                                    softWrap: true,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: isCurrentTrack
                                                          ? AuroraColors
                                                                .electricMintCyan
                                                          : AuroraColors
                                                                .crispLight,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontSize: 14,
                                                    ),
                                                  ),
                                                  if (artist != null &&
                                                      artist.isNotEmpty) ...<
                                                    Widget
                                                  >[
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      artist,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                        color: AuroraColors
                                                            .mutedSlate,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Text(
                                              type ==
                                                      SmartPlaylistType
                                                          .mostPlayed
                                                  ? '${track.playCount} plays'
                                                  : formatTrackDuration(
                                                      track.durationMs == null
                                                          ? null
                                                          : Duration(
                                                              milliseconds: track
                                                                  .durationMs!,
                                                            ),
                                                    ),
                                              style: const TextStyle(
                                                color: AuroraColors.mutedSlate,
                                                fontSize: 12,
                                                fontFeatures:
                                                    tabularNumericFeatures,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottomSafePadding + 10,
                  child: const MiniPlayerBar(),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
