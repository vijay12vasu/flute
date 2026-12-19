import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../audio/playback_snapshot.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../core/config/app_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/az_side_scrubber.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/aggregated_music_provider.dart';
import '../../../online_music/online_music_provider.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../playlists/presentation/playlist_providers.dart';
import '../../search/presentation/artist_album_screen.dart';
import '../../search/presentation/paste_link_dialog.dart';
import '../../settings/presentation/settings_screen.dart';
import '../audio_file_picker.dart';
import 'library_providers.dart';

/// 60/120fps Sliver-driven Library Vault screen strictly containing Google
/// Drive songs and user-pasted URLs (`inLibrary == true`), with category
/// filters, Play All / Shuffle / Sort / Upload MP3 / Paste Link strip,
/// dense 48x48 artwork rows, swipe gestures, and multi-select batch actions.
class LibraryScreen extends ConsumerStatefulWidget {
  /// Creates a [LibraryScreen].
  const LibraryScreen({
    super.key,
    required this.account,
    this.scrollToTopTrigger,
  });

  final CloudAccount account;
  final ValueListenable<int>? scrollToTopTrigger;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final Set<int> _selectedTrackIds = <int>{};
  String? _postUploadNotice;

  bool get _isMultiSelect => _selectedTrackIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.scrollToTopTrigger?.addListener(_scrollToTop);
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollToTopTrigger != widget.scrollToTopTrigger) {
      oldWidget.scrollToTopTrigger?.removeListener(_scrollToTop);
      widget.scrollToTopTrigger?.addListener(_scrollToTop);
    }
  }

  @override
  void dispose() {
    widget.scrollToTopTrigger?.removeListener(_scrollToTop);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) {
      return;
    }
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<Track>> tracksAsync = ref.watch(
      filteredLibraryTracksProvider(widget.account.id),
    );
    final LibraryFilterOption currentFilter = ref.watch(
      libraryFilterOptionProvider,
    );
    final LibrarySortOption currentSort = ref.watch(librarySortOptionProvider);
    final MultiUploadProgress? uploadProgress = ref.watch(
      libraryUploadProgressProvider,
    );
    final int? playingTrackId = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack?.trackId),
    );
    final bool isPlaybackPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.isPlaying),
    );
    final bool isCloudMode = widget.account.cloudType.isCloud;
    final bool hasMiniPlayer = playingTrackId != null;
    final double bottomDockSpace =
        MediaQuery.paddingOf(context).bottom +
        MediaQuery.viewInsetsOf(context).bottom +
        84;
    final double bottomPadding =
        (hasMiniPlayer ? 86 : 16) + bottomDockSpace + (_isMultiSelect ? 76 : 0);

    final List<Track> visibleTracks = tracksAsync.value ?? const <Track>[];

    return SafeArea(
      bottom: false,
      child: Stack(
        children: <Widget>[
          Column(
            children: <Widget>[
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
                child: _isMultiSelect
                    ? Row(
                        children: <Widget>[
                          IconButton(
                            tooltip: 'Exit selection',
                            icon: const Icon(
                              FluteIcons.close,
                              color: AuroraColors.crispLight,
                            ),
                            onPressed: () {
                              setState(() {
                                _selectedTrackIds.clear();
                              });
                            },
                          ),
                          Expanded(
                            child: Text(
                              '${_selectedTrackIds.length} selected',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          AuroraGlassPill(
                            icon: FluteIcons.grid,
                            label: 'Select All',
                            accentColor: AuroraColors.electricMintCyan,
                            onTap: () {
                              setState(() {
                                _selectedTrackIds.addAll(
                                  visibleTracks.map((t) => t.id),
                                );
                              });
                            },
                          ),
                        ],
                      )
                    : Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  'Your Vault',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.studioWhite,
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.7,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  isCloudMode
                                      ? '${visibleTracks.length} songs • ${AppConfig.cloudFolderName}'
                                      : '${visibleTracks.length} songs • Device Mode',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.coolGrey,
                                    fontSize: 12.5,
                                    fontFeatures: tabularNumericFeatures,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          AuroraIconCapsule(
                            tooltip: isCloudMode ? 'Upload MP3' : 'Add MP3',
                            icon: isCloudMode
                                ? FluteIcons.upload
                                : FluteIcons.musicNotesPlus,
                            onPressed: uploadProgress != null
                                ? null
                                : _uploadSongs,
                          ),
                          const SizedBox(width: 8),
                          AuroraIconCapsule(
                            tooltip: 'Paste Link',
                            icon: FluteIcons.linkSimple,
                            onPressed: () => showPasteAnyLinkDialog(
                              context,
                              account: widget.account,
                            ),
                          ),
                          const SizedBox(width: 8),
                          AuroraIconCapsule(
                            tooltip: 'Account & Settings',
                            icon: FluteIcons.user,
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      SettingsScreen(account: widget.account),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
              ),

              if (!_isMultiSelect)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.09),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.15),
                        width: 0.85,
                      ),
                    ),
                    child: SizedBox(
                      height: 46,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (String value) {
                          setState(() {});
                          ref
                              .read(librarySearchQueryProvider.notifier)
                              .setQuery(value);
                        },
                        decoration: InputDecoration(
                          hintText: 'Search vault songs...',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          prefixIcon: const Icon(
                            FluteIcons.search,
                            color: AuroraColors.coolGrey,
                            size: 20,
                          ),
                          suffixIcon: _searchController.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear search',
                                  icon: const Icon(
                                    FluteIcons.close,
                                    color: AuroraColors.coolGrey,
                                  ),
                                  onPressed: () {
                                    _searchController.clear();
                                    ref
                                        .read(
                                          librarySearchQueryProvider.notifier,
                                        )
                                        .setQuery('');
                                    setState(() {});
                                  },
                                ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // Live Upload Progress or Post-Upload Notice
              if (uploadProgress != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: AuroraGlassCard(
                    borderRadius: 16,
                    highlighted: true,
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Icon(
                              FluteIcons.cloudUpload,
                              size: 18,
                              color: AuroraColors.electricMintCyan,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Uploading ${uploadProgress.fileIndex + 1}/${uploadProgress.totalFiles}: ${uploadProgress.fileName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.crispLight,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Text(
                              '${(uploadProgress.fileFraction * 100).round()}%',
                              style: const TextStyle(
                                color: AuroraColors.electricMintCyan,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: uploadProgress.fileFraction,
                            minHeight: 5,
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .surface
                                .withValues(alpha: 0.8),
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              AuroraColors.electricMintCyan,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              if (_postUploadNotice != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: AuroraGlassCard(
                    borderRadius: 16,
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    child: Row(
                      children: <Widget>[
                        const Icon(
                          FluteIcons.checkCircle,
                          color: AuroraColors.electricMintCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _postUploadNotice!,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Dismiss notice',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            FluteIcons.close,
                            size: 18,
                            color: AuroraColors.mutedSlate,
                          ),
                          onPressed: () {
                            setState(() {
                              _postUploadNotice = null;
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                ),

              // 60/120fps Sliver Vault List
              Expanded(
                child: RefreshIndicator(
                  color: AuroraColors.electricMintCyan,
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  onRefresh: _syncLibrary,
                  child: tracksAsync.when(
                    loading: () => const Center(
                      child: CircularProgressIndicator(
                        color: AuroraColors.electricMintCyan,
                      ),
                    ),
                    error: (Object error, _) => CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: <Widget>[
                        SliverPadding(
                          padding: const EdgeInsets.all(24),
                          sliver: SliverToBoxAdapter(
                            child: Text(
                              'Failed to load tracks: $error',
                              style: const TextStyle(
                                color: AuroraColors.errorCoral,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ],
                    ),
                    data: (List<Track> tracks) {
                      final bool hasFilter =
                          _searchController.text.trim().isNotEmpty ||
                          currentFilter != LibraryFilterOption.allVault;
                      final Widget controlsSliver = _isMultiSelect
                          ? const SliverToBoxAdapter(child: SizedBox.shrink())
                          : SliverPadding(
                              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                              sliver: SliverToBoxAdapter(
                                child: _buildLibraryHeaderControls(
                                  currentFilter: currentFilter,
                                  currentSort: currentSort,
                                  uploadProgress: uploadProgress,
                                  visibleTracks: visibleTracks,
                                  isCloudMode: isCloudMode,
                                ),
                              ),
                            );

                      if (tracks.isEmpty) {
                        return CustomScrollView(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          physics: const AlwaysScrollableScrollPhysics(),
                          scrollCacheExtent: const ScrollCacheExtent.pixels(
                            600,
                          ),
                          slivers: <Widget>[
                            controlsSliver,
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                24,
                                12,
                                24,
                                bottomPadding,
                              ),
                              sliver: SliverToBoxAdapter(
                                child: AuroraGlassCard(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      const Icon(
                                        FluteIcons.musicNotes,
                                        size: 46,
                                        color: AuroraColors.electricMintCyan,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        hasFilter
                                            ? 'No matching vault songs'
                                            : 'Your cloud vault is empty',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge,
                                        textAlign: TextAlign.center,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        hasFilter
                                            ? 'Try clearing your search or category filter.'
                                            : 'Upload audio files directly to ${AppConfig.cloudFolderName} or paste a link to keep here.',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium,
                                        textAlign: TextAlign.center,
                                      ),
                                      if (!hasFilter) ...<Widget>[
                                        const SizedBox(height: 18),
                                        Wrap(
                                          alignment: WrapAlignment.center,
                                          spacing: 10,
                                          runSpacing: 8,
                                          children: <Widget>[
                                            AuroraAccentButton(
                                              label: 'Upload MP3',
                                              icon: FluteIcons.fileUpload,
                                              expand: false,
                                              onPressed: _uploadSongs,
                                            ),
                                            AuroraGlassPill(
                                              icon: FluteIcons.linkSimple,
                                              label: 'Paste Link',
                                              onTap: () =>
                                                  showPasteAnyLinkDialog(
                                                    context,
                                                    account: widget.account,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      }

                      final bool showAzRail =
                          currentSort == LibrarySortOption.alphabetical &&
                          tracks.length >= 12;

                      return Stack(
                        children: <Widget>[
                          CustomScrollView(
                            controller: _scrollController,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            physics: const AlwaysScrollableScrollPhysics(),
                            scrollCacheExtent: const ScrollCacheExtent.pixels(
                              600,
                            ),
                            slivers: <Widget>[
                              controlsSliver,
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  16,
                                  2,
                                  showAzRail ? 28 : 16,
                                  bottomPadding,
                                ),
                                sliver: SliverFixedExtentList(
                                  itemExtent: 80,
                                  delegate: SliverChildBuilderDelegate((
                                    BuildContext context,
                                    int index,
                                  ) {
                                    final Track track = tracks[index];
                                    final bool isPlayingTrack =
                                        playingTrackId == track.id;
                                    final bool isSelected = _selectedTrackIds
                                        .contains(track.id);
                                    final bool isPastedLink =
                                        track.sourceType !=
                                        TrackSourceTypes.cloud;
                                    final String? artist = isPastedLink
                                        ? track.artist?.trim()
                                        : null;

                                    return RepaintBoundary(
                                      key: ValueKey<String>(
                                        'lib-track-${track.id}-${track.remoteFileId}',
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 4,
                                        ),
                                        child: AuroraTrackSwipeRow(
                                          dismissKey: ValueKey<String>(
                                            'lib-dismiss-${track.id}-${track.remoteFileId}',
                                          ),
                                          enabled: !_isMultiSelect,
                                          rightLabel: 'Play Next',
                                          rightIcon: FluteIcons.playlist,
                                          leftLabel: 'Add to Playlist',
                                          leftIcon: FluteIcons.playlistAdd,
                                          onSwipeRight: () =>
                                              _handleTrackAction(
                                                'play_next',
                                                track,
                                              ),
                                          onSwipeLeft: () => _handleTrackAction(
                                            'add_playlist',
                                            track,
                                          ),
                                          child: AuroraSpringPressable(
                                            child: GestureDetector(
                                              onLongPress: () {
                                                HapticFeedback.mediumImpact();
                                                setState(() {
                                                  _selectedTrackIds.add(
                                                    track.id,
                                                  );
                                                });
                                              },
                                              child: Material(
                                                color:
                                                    (isPlayingTrack ||
                                                        isSelected)
                                                    ? Theme.of(context)
                                                          .colorScheme
                                                          .primary
                                                          .withValues(
                                                            alpha: 0.10,
                                                          )
                                                    : Colors.transparent,
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                child: InkWell(
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  onTap: () {
                                                    if (_isMultiSelect) {
                                                      setState(() {
                                                        if (isSelected) {
                                                          _selectedTrackIds
                                                              .remove(track.id);
                                                        } else {
                                                          _selectedTrackIds.add(
                                                            track.id,
                                                          );
                                                        }
                                                      });
                                                      return;
                                                    }
                                                    HapticFeedback.selectionClick();
                                                    ref
                                                        .read(
                                                          playbackControllerProvider
                                                              .notifier,
                                                        )
                                                        .playDriftTracks(
                                                          tracks,
                                                          startIndex: index,
                                                          expectedTrackId:
                                                              track.id,
                                                        );
                                                  },
                                                  child: Padding(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 8,
                                                          vertical: 8,
                                                        ),
                                                    child: Row(
                                                      children: <Widget>[
                                                        if (_isMultiSelect)
                                                          Checkbox(
                                                            value: isSelected,
                                                            activeColor:
                                                                AuroraColors
                                                                    .electricMintCyan,
                                                            checkColor:
                                                                Theme.of(
                                                                      context,
                                                                    )
                                                                    .colorScheme
                                                                    .onPrimary,
                                                            onChanged: (_) {
                                                              setState(() {
                                                                if (isSelected) {
                                                                  _selectedTrackIds
                                                                      .remove(
                                                                        track
                                                                            .id,
                                                                      );
                                                                } else {
                                                                  _selectedTrackIds
                                                                      .add(
                                                                        track
                                                                            .id,
                                                                      );
                                                                }
                                                              });
                                                            },
                                                          )
                                                        else if (isPastedLink &&
                                                            (track.artworkUrl
                                                                    ?.trim()
                                                                    .isNotEmpty ??
                                                                false))
                                                          Stack(
                                                            alignment: Alignment
                                                                .center,
                                                            children: <Widget>[
                                                              OnlineTrackArtwork(
                                                                artworkUrl: track
                                                                    .artworkUrl,
                                                                size: 54,
                                                                borderRadius:
                                                                    10,
                                                                fallbackChild:
                                                                    _TrackLeadingBadge(
                                                                      isCurrent:
                                                                          isPlayingTrack,
                                                                      isPlaying:
                                                                          isPlaybackPlaying,
                                                                    ),
                                                              ),
                                                              if (isPlayingTrack)
                                                                Container(
                                                                  width: 54,
                                                                  height: 54,
                                                                  decoration: BoxDecoration(
                                                                    color: Colors
                                                                        .black
                                                                        .withValues(
                                                                          alpha:
                                                                              0.56,
                                                                        ),
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                          10,
                                                                        ),
                                                                  ),
                                                                  child: Center(
                                                                    child: AnimatedMiniEqualizer(
                                                                      isPlaying:
                                                                          isPlaybackPlaying,
                                                                      size: 18,
                                                                    ),
                                                                  ),
                                                                ),
                                                            ],
                                                          )
                                                        else
                                                          _TrackLeadingBadge(
                                                            isCurrent:
                                                                isPlayingTrack,
                                                            isPlaying:
                                                                isPlaybackPlaying,
                                                          ),
                                                        const SizedBox(
                                                          width: 12,
                                                        ),
                                                        Expanded(
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: <Widget>[
                                                              if (isPlayingTrack)
                                                                MarqueeText(
                                                                  track.title,
                                                                  style: const TextStyle(
                                                                    color: AuroraColors
                                                                        .electricMintCyan,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w700,
                                                                    fontSize:
                                                                        14,
                                                                  ),
                                                                )
                                                              else
                                                                Text(
                                                                  track.title,
                                                                  maxLines: 2,
                                                                  softWrap:
                                                                      true,
                                                                  overflow:
                                                                      TextOverflow
                                                                          .ellipsis,
                                                                  style: const TextStyle(
                                                                    color: AuroraColors
                                                                        .crispLight,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w600,
                                                                    fontSize:
                                                                        14,
                                                                  ),
                                                                ),
                                                              if (artist !=
                                                                      null &&
                                                                  artist
                                                                      .isNotEmpty) ...<
                                                                Widget
                                                              >[
                                                                const SizedBox(
                                                                  height: 2,
                                                                ),
                                                                Text(
                                                                  artist,
                                                                  maxLines: 1,
                                                                  overflow:
                                                                      TextOverflow
                                                                          .ellipsis,
                                                                  style: const TextStyle(
                                                                    color: AuroraColors
                                                                        .mutedSlate,
                                                                    fontSize:
                                                                        12,
                                                                  ),
                                                                ),
                                                              ],
                                                              const SizedBox(
                                                                height: 3,
                                                              ),
                                                              Row(
                                                                children: <Widget>[
                                                                  Tooltip(
                                                                    message:
                                                                        track.sourceType ==
                                                                            TrackSourceTypes.youtube
                                                                        ? 'YouTube Audio Link'
                                                                        : (isPastedLink
                                                                              ? 'Pasted Audio Link'
                                                                              : 'Cloud Vault Track'),
                                                                    child: Icon(
                                                                      isPastedLink
                                                                          ? FluteIcons.link
                                                                          : (track.sourceType == TrackSourceTypes.local
                                                                                ? FluteIcons.audioFile
                                                                                : FluteIcons.cloud),
                                                                      size: 13,
                                                                      color:
                                                                          isPastedLink
                                                                          ? AuroraColors.auroraViolet
                                                                          : AuroraColors.electricMintCyan,
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                    width: 6,
                                                                  ),
                                                                  Text(
                                                                    formatTrackDuration(
                                                                      track.durationMs ==
                                                                              null
                                                                          ? null
                                                                          : Duration(
                                                                              milliseconds: track.durationMs!,
                                                                            ),
                                                                    ),
                                                                    style: const TextStyle(
                                                                      color: AuroraColors
                                                                          .mutedSlate,
                                                                      fontSize:
                                                                          12,
                                                                      fontFeatures:
                                                                          tabularNumericFeatures,
                                                                    ),
                                                                  ),
                                                                  if (track
                                                                      .isFavorite) ...<
                                                                    Widget
                                                                  >[
                                                                    const SizedBox(
                                                                      width: 8,
                                                                    ),
                                                                    const Icon(
                                                                      Icons
                                                                          .favorite_rounded,
                                                                      size: 13,
                                                                      color: AuroraColors
                                                                          .electricMintCyan,
                                                                    ),
                                                                  ],
                                                                ],
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                        if (!_isMultiSelect)
                                                          PopupMenuButton<
                                                            String
                                                          >(
                                                            tooltip:
                                                                'Track options',
                                                            icon: const Icon(
                                                              FluteIcons.more,
                                                              color: AuroraColors
                                                                  .mutedSlate,
                                                            ),
                                                            color:
                                                                Theme.of(
                                                                      context,
                                                                    )
                                                                    .colorScheme
                                                                    .surface,
                                                            onSelected:
                                                                (
                                                                  String action,
                                                                ) =>
                                                                    _handleTrackAction(
                                                                      action,
                                                                      track,
                                                                    ),
                                                            itemBuilder: (_) => <PopupMenuEntry<String>>[
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value:
                                                                    'play_next',
                                                                child: Text(
                                                                  'Play Next',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value:
                                                                    'add_queue',
                                                                child: Text(
                                                                  'Play Last',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'add_playlist',
                                                                child: Text(
                                                                  'Add to Playlist',
                                                                ),
                                                              ),
                                                              if (artist !=
                                                                      null &&
                                                                  artist
                                                                      .isNotEmpty)
                                                                const PopupMenuItem<
                                                                  String
                                                                >(
                                                                  value: 'go_artist',
                                                                  child: Text(
                                                                    'Go to Artist',
                                                                  ),
                                                                ),
                                                              PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'toggle_favorite',
                                                                child: Text(
                                                                  track.isFavorite
                                                                      ? 'Remove from Favorites'
                                                                      : 'Add to Favorites',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'rename_song',
                                                                child: Text(
                                                                  'Rename Song',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'fix_metadata',
                                                                child: Text(
                                                                  'Fix Artwork & Tags',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'snooze',
                                                                child: Text(
                                                                  'Snooze for 30 Days',
                                                                ),
                                                              ),
                                                              PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'exclude_taste',
                                                                child: Text(
                                                                  track.excludedFromTaste
                                                                      ? 'Include in Taste Profile'
                                                                      : 'Exclude from Taste Profile',
                                                                ),
                                                              ),
                                                              const PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'share',
                                                                child: Text(
                                                                  'Share Song',
                                                                ),
                                                              ),
                                                              const PopupMenuDivider(),
                                                              PopupMenuItem<
                                                                String
                                                              >(
                                                                value: 'delete_cloud',
                                                                child: Text(
                                                                  track.sourceType ==
                                                                          TrackSourceTypes
                                                                              .cloud
                                                                      ? 'Delete from Cloud'
                                                                      : 'Remove from Library',
                                                                  style: const TextStyle(
                                                                    color: AuroraColors
                                                                        .errorCoral,
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }, childCount: tracks.length),
                                ),
                              ),
                            ],
                          ),
                          if (showAzRail)
                            AzSideScrubber(
                              titles: tracks
                                  .map((Track t) => t.title)
                                  .toList(growable: false),
                              onJumpToIndex: (int targetIndex) {
                                if (_scrollController.hasClients) {
                                  final double
                                  offset = (targetIndex * 76.0 + 180.0).clamp(
                                    0.0,
                                    _scrollController.position.maxScrollExtent,
                                  );
                                  _scrollController.jumpTo(offset);
                                }
                              },
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),

          // Floating Multi-Select Batch Action Bar
          if (_isMultiSelect)
            Positioned(
              left: 12,
              right: 12,
              bottom: hasMiniPlayer ? 88 : 12,
              child: AuroraGlassCard(
                useBackdropBlur: false,
                highlighted: true,
                borderRadius: 18,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    TextButton.icon(
                      icon: const Icon(FluteIcons.playlist, size: 18),
                      label: const Text('Add to Queue'),
                      onPressed: () => _batchAddToQueue(visibleTracks),
                    ),
                    TextButton.icon(
                      icon: const Icon(FluteIcons.playlistAdd, size: 18),
                      label: const Text('Add to Playlist'),
                      onPressed: () => _batchAddToPlaylist(visibleTracks),
                    ),
                    TextButton.icon(
                      icon: const Icon(FluteIcons.musicNotesPlus, size: 18),
                      label: const Text('Turn Into Playlist'),
                      onPressed: () => _batchCreatePlaylist(visibleTracks),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: AuroraColors.errorCoral,
                      ),
                      icon: const Icon(FluteIcons.delete, size: 18),
                      label: const Text('Delete'),
                      onPressed: () => _batchDelete(visibleTracks),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Track> _selectedTracksFrom(List<Track> visible) {
    return visible
        .where((Track t) => _selectedTrackIds.contains(t.id))
        .toList(growable: false);
  }

  Future<void> _batchAddToQueue(List<Track> visible) async {
    final List<Track> selected = _selectedTracksFrom(visible);
    if (selected.isEmpty) {
      return;
    }
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );
    for (final Track t in selected) {
      await playback.addToQueue(PlayableTrack.fromTrack(t));
    }
    if (mounted) {
      setState(() {
        _selectedTrackIds.clear();
      });
      showTopFloatingPill(
        context,
        message: 'Added ${selected.length} songs to queue',
        icon: FluteIcons.playlist,
      );
    }
  }

  Future<void> _batchAddToPlaylist(List<Track> visible) async {
    final List<Track> selected = _selectedTracksFrom(visible);
    if (selected.isEmpty || !mounted) {
      return;
    }
    await showAddToPlaylistSheet(
      context,
      ref,
      tracks: selected,
      cloudType: widget.account.cloudType,
    );
    if (mounted) {
      setState(() {
        _selectedTrackIds.clear();
      });
    }
  }

  Future<void> _batchCreatePlaylist(List<Track> visible) async {
    final List<Track> selected = _selectedTracksFrom(visible);
    if (selected.isEmpty || !mounted) {
      return;
    }
    final String? name = await showPlaylistNameDialog(
      context,
      title: 'Turn Selection Into Playlist',
      confirmLabel: 'Create',
    );
    if (name == null || !mounted) {
      return;
    }
    await ref
        .read(playlistRepositoryProvider)
        .createPlaylistWithTracks(
          name: name,
          tracks: selected,
          cloudType: widget.account.cloudType,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (mounted) {
      setState(() {
        _selectedTrackIds.clear();
      });
      showTopFloatingPill(
        context,
        message: 'Created playlist "$name" (${selected.length} songs)',
        icon: FluteIcons.checklist,
      );
    }
  }

  Future<void> _batchDelete(List<Track> visible) async {
    final List<Track> selected = _selectedTracksFrom(visible);
    if (selected.isEmpty) {
      return;
    }
    await _confirmAndDeleteTracks(selected);
    if (mounted) {
      setState(() {
        _selectedTrackIds.clear();
      });
    }
  }

  Future<void> _syncLibrary() async {
    if (!widget.account.cloudType.isCloud) {
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Device library is up to date',
          icon: FluteIcons.checkCircle,
        );
      }
      return;
    }
    try {
      await ref
          .read(libraryRepositoryProvider)
          .syncAccountLibrary(
            cloudAccountId: widget.account.id,
            cloudType: widget.account.cloudType,
          );
      await ref
          .read(playlistRepositoryProvider)
          .restorePlaylistsFromCloud(
            cloudType: widget.account.cloudType,
            cloudAccountId: widget.account.id,
          );
    } catch (error) {
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Sync failed: $error',
          isError: true,
        );
      }
    }
  }

  Future<void> _uploadSongs() async {
    final List<CloudUploadRequest> picked = await ref
        .read(audioFilePickerProvider)
        .pickAudioFiles();
    if (picked.isEmpty) {
      return;
    }

    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    if (!widget.account.cloudType.isCloud) {
      final OnlineMusicProvider musicProvider = ref.read(onlineMusicProvider);
      final List<Track> added = await libraryRepo.addLocalAudioFiles(
        cloudAccountId: widget.account.id,
        requests: picked,
        metadataLookup: musicProvider is AggregatedOnlineMusicProvider
            ? musicProvider.lookupLocalTrackMetadata
            : null,
      );
      if (mounted && added.isNotEmpty) {
        setState(() {
          _postUploadNotice =
              'Added ${added.length} local ${added.length == 1 ? 'song' : 'songs'} to your Device Library.';
        });
      }
      return;
    }
    final DuplicateUploadAnalysis dupAnalysis = await libraryRepo
        .findDuplicateUploadMatches(
          cloudAccountId: widget.account.id,
          requests: picked,
        );

    List<CloudUploadRequest> toUpload = picked;
    if (dupAnalysis.hasDuplicates && mounted) {
      final _DuplicateDecision? decision = await showDialog<_DuplicateDecision>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            backgroundColor: Theme.of(dialogContext).colorScheme.surface,
            title: const Text('Duplicate Songs Detected'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${dupAnalysis.duplicates.length} ${dupAnalysis.duplicates.length == 1 ? 'song matches' : 'songs match'} files already in ${AppConfig.cloudFolderName}:',
                  style: const TextStyle(color: AuroraColors.mutedSlate),
                ),
                const SizedBox(height: 10),
                ...dupAnalysis.duplicates
                    .take(4)
                    .map(
                      (CloudUploadRequest r) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• ${r.title ?? r.fileName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AuroraColors.crispLight,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_DuplicateDecision.uploadAll),
                child: const Text('Upload All'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext)
                        .pop(_DuplicateDecision.skipDuplicates),
                child: const Text('Skip Duplicates'),
              ),
            ],
          );
        },
      );

      if (decision == null) {
        return;
      }
      if (decision == _DuplicateDecision.skipDuplicates) {
        toUpload = dupAnalysis.uniqueRequests;
        if (toUpload.isEmpty) {
          if (mounted) {
            showTopFloatingPill(
              context,
              message: 'Skipped duplicate songs — nothing to upload.',
              icon: FluteIcons.info,
            );
          }
          return;
        }
      }
    }

    final progressNotifier = ref.read(libraryUploadProgressProvider.notifier);
    try {
      final List<Track> uploaded = await libraryRepo.uploadAudioFiles(
        cloudAccountId: widget.account.id,
        cloudType: widget.account.cloudType,
        requests: toUpload,
        onProgress: progressNotifier.setProgress,
      );

      if (mounted && uploaded.isNotEmpty) {
        setState(() {
          _postUploadNotice =
              'Uploaded ${uploaded.length} ${uploaded.length == 1 ? 'song' : 'songs'} to ${AppConfig.cloudFolderName}. It is safe to delete the local copy from your phone.';
        });
      }
    } catch (error) {
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Upload failed: $error',
          isError: true,
        );
      }
    } finally {
      progressNotifier.setProgress(null);
    }
  }

  Future<void> _handleTrackAction(String action, Track track) async {
    final PlayableTrack playable = PlayableTrack.fromTrack(track);
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );

    switch (action) {
      case 'play_next':
        final FlutePlaybackSnapshot beforeState = ref.read(
          playbackControllerProvider,
        );
        final bool wasEmptyQueue = beforeState.queue.isEmpty;
        await playback.playNext(playable);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Playing "${track.title}" next',
            icon: FluteIcons.playlist,
            duration: const Duration(seconds: 4),
            actionLabel: 'Undo',
            onAction: () {
              final FlutePlaybackSnapshot nowState = ref.read(
                playbackControllerProvider,
              );
              if (nowState.queue.isEmpty) {
                return;
              }
              final int removeIndex = wasEmptyQueue
                  ? 0
                  : (nowState.currentIndex + 1).clamp(
                      0,
                      nowState.queue.length - 1,
                    );
              playback.removeFromQueue(removeIndex);
            },
          );
        }
      case 'add_queue':
        await playback.addToQueue(playable);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Added "${track.title}" to queue',
            icon: FluteIcons.playlist,
          );
        }
      case 'add_playlist':
        if (mounted) {
          await showAddToPlaylistSheet(
            context,
            ref,
            tracks: <Track>[track],
            cloudType: widget.account.cloudType,
          );
        }
      case 'toggle_favorite':
        HapticFeedback.lightImpact();
        final bool nextFav = await ref
            .read(libraryRepositoryProvider)
            .toggleFavorite(track.id);
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: nextFav
                ? 'Added "${track.title}" to Favorites'
                : 'Removed "${track.title}" from Favorites',
            icon: nextFav ? FluteIcons.heartFill : FluteIcons.heart,
          );
        }
      case 'go_artist':
        final String? artist = track.artist?.trim();
        if (artist != null && artist.isNotEmpty && mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ArtistAlbumScreen(
                account: widget.account,
                title: artist.split(',').first.trim(),
                isAlbum: false,
                heroArtworkUrl: track.artworkUrl,
              ),
            ),
          );
        }
      case 'rename_song':
        if (mounted) {
          await _renameSong(track);
        }
      case 'fix_metadata':
        final Track? fixed = await ref
            .read(artworkTagFixerServiceProvider)
            .fixTrackMetadata(track);
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: fixed != null
                ? 'Updated tags & artwork for "${fixed.title}"'
                : 'No cleaner tags found for "${track.title}"',
            icon: fixed != null ? FluteIcons.sparkle : FluteIcons.info,
          );
        }
      case 'snooze':
        await ref.read(libraryRepositoryProvider).snoozeTrack(track.id);
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Snoozed "${track.title}" for 30 days',
            icon: FluteIcons.snooze,
          );
        }
      case 'exclude_taste':
        final bool next = !track.excludedFromTaste;
        await ref
            .read(libraryRepositoryProvider)
            .setExcludedFromTaste(track.id, next);
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: next
                ? 'Excluded from Smart Shuffle & recommendations'
                : 'Included in Taste Profile',
            icon: FluteIcons.chart,
          );
        }
      case 'share':
        final String shareLabel = (track.artist?.trim().isNotEmpty ?? false)
            ? '${track.title} — ${track.artist}'
            : track.title;
        await NativeDeviceFeatures.instance.shareText(
          text: 'Listen to $shareLabel on Flute',
          subject: track.title,
        );
      case 'delete_cloud':
        if (mounted) {
          await _confirmAndDeleteTracks(<Track>[track]);
        }
    }
  }

  Future<void> _renameSong(Track track) async {
    final String? newTitle = await showPlaylistNameDialog(
      context,
      title: 'Rename Song',
      confirmLabel: 'Save',
      initialName: track.title,
    );
    if (newTitle == null || newTitle == track.title) {
      return;
    }
    final Track updated = await ref
        .read(libraryRepositoryProvider)
        .renameTrack(track: track, newTitle: newTitle);
    ref
        .read(playbackControllerProvider.notifier)
        .updateTrackTitle(updated.id, updated.title);
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
  }

  Future<void> _confirmAndDeleteTracks(List<Track> tracks) async {
    final bool allLocalOnly = tracks.every(
      (Track t) => t.sourceType != TrackSourceTypes.cloud,
    );
    final bool anyCloud = tracks.any(
      (Track t) => t.sourceType == TrackSourceTypes.cloud,
    );
    final String dialogTitle = allLocalOnly
        ? 'Remove from Library'
        : 'Delete from Cloud';
    final String label = allLocalOnly
        ? (tracks.length == 1
              ? 'Remove "${tracks.single.title}" from your library?'
              : 'Remove ${tracks.length} online tracks from your library?')
        : (tracks.length == 1
              ? 'Delete "${tracks.single.title}" from ${widget.account.cloudType.displayName}?'
              : 'Delete ${tracks.length} songs from ${widget.account.cloudType.displayName}?');
    final String subtitle = anyCloud
        ? 'This permanently removes cloud audio files from ${AppConfig.cloudFolderName}.'
        : 'Only removes saved metadata from Flute.';

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: Theme.of(dialogContext).colorScheme.surface,
          title: Text(dialogTitle),
          content: Text(
            '$label\n\n$subtitle',
            style: const TextStyle(color: AuroraColors.mutedSlate),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AuroraColors.errorCoral,
                foregroundColor: AuroraColors.crispLight,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(allLocalOnly ? 'Remove' : 'Delete'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    try {
      final List<Track> deleted = await ref
          .read(libraryRepositoryProvider)
          .deleteTracks(tracks);
      final Set<String> deletedRemoteIds = deleted
          .map((Track t) => t.remoteFileId)
          .toSet();
      await ref
          .read(playbackControllerProvider.notifier)
          .removeDeletedTracks(deletedRemoteIds);
      await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);

      if (mounted) {
        showTopFloatingPill(
          context,
          message: allLocalOnly
              ? 'Removed ${deleted.length} ${deleted.length == 1 ? 'track' : 'tracks'}'
              : 'Deleted ${deleted.length} ${deleted.length == 1 ? 'song' : 'songs'} from cloud',
          icon: FluteIcons.delete,
        );
      }
    } catch (error) {
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Delete failed: $error',
          isError: true,
        );
      }
    }
  }

  Widget _buildLibraryHeaderControls({
    required LibraryFilterOption currentFilter,
    required LibrarySortOption currentSort,
    required MultiUploadProgress? uploadProgress,
    required List<Track> visibleTracks,
    required bool isCloudMode,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: LibraryFilterOption.values
              .map((LibraryFilterOption option) {
                final bool selected = option == currentFilter;
                final String chipLabel =
                    option == LibraryFilterOption.driveSongs && !isCloudMode
                    ? 'Local MP3s'
                    : option.label;
                return AuroraFilterCapsule(
                  label: chipLabel,
                  selected: selected,
                  onTap: () {
                    ref
                        .read(libraryFilterOptionProvider.notifier)
                        .setFilterOption(option);
                  },
                );
              })
              .toList(growable: false),
        ),
        const SizedBox(height: 12),
        Row(
          children: <Widget>[
            Expanded(
              child: AuroraAccentButton(
                label: 'Play All',
                icon: FluteIcons.play,
                onPressed: visibleTracks.isEmpty
                    ? null
                    : () => ref
                          .read(playbackControllerProvider.notifier)
                          .playDriftTracks(visibleTracks),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AuroraGlassButton(
                label: 'Shuffle',
                icon: FluteIcons.shuffle,
                onPressed: visibleTracks.isEmpty
                    ? null
                    : () => ref
                          .read(playbackControllerProvider.notifier)
                          .playDriftTracksShuffled(visibleTracks),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            PopupMenuButton<LibrarySortOption>(
              tooltip: 'Sort Vault',
              color: Theme.of(context).colorScheme.surface,
              onSelected: (LibrarySortOption option) {
                ref
                    .read(librarySortOptionProvider.notifier)
                    .setSortOption(option);
              },
              itemBuilder: (_) => LibrarySortOption.values
                  .map(
                    (LibrarySortOption option) =>
                        PopupMenuItem<LibrarySortOption>(
                          value: option,
                          child: Row(
                            children: <Widget>[
                              Icon(
                                option == currentSort
                                    ? FluteIcons.done
                                    : FluteIcons.sort,
                                size: 16,
                                color: option == currentSort
                                    ? AuroraColors.electricMintCyan
                                    : AuroraColors.mutedSlate,
                              ),
                              const SizedBox(width: 8),
                              Text(option.label),
                            ],
                          ),
                        ),
                  )
                  .toList(growable: false),
              child: AuroraGlassPill(
                icon: FluteIcons.sort,
                label: 'Sort: ${currentSort.label}',
              ),
            ),
            AuroraGlassButton(
              compact: true,
              expand: false,
              icon: isCloudMode
                  ? FluteIcons.upload
                  : FluteIcons.musicNotesPlus,
              label: isCloudMode ? 'Upload MP3' : 'Add MP3',
              accentColor: AuroraColors.electricMintCyan,
              isActive: true,
              onPressed: uploadProgress != null ? null : _uploadSongs,
            ),
            AuroraGlassButton(
              compact: true,
              expand: false,
              icon: FluteIcons.linkSimple,
              label: 'Paste Link',
              onPressed: () =>
                  showPasteAnyLinkDialog(context, account: widget.account),
            ),
          ],
        ),
      ],
    );
  }
}

enum _DuplicateDecision { skipDuplicates, uploadAll }

class _TrackLeadingBadge extends StatelessWidget {
  const _TrackLeadingBadge({required this.isCurrent, required this.isPlaying});

  final bool isCurrent;
  final bool isPlaying;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Container(
        width: 54,
        height: 54,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              AuroraColors.studioIndigo.withValues(alpha: 0.28),
              Theme.of(context).colorScheme.surface,
            ],
          ),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.12),
            width: 0.75,
          ),
        ),
        child: Center(
          child: isCurrent
              ? AnimatedMiniEqualizer(isPlaying: isPlaying, size: 18)
              : const Icon(
                  FluteIcons.musicNote,
                  color: AuroraColors.studioWhite,
                  size: 21,
                ),
        ),
      ),
    );
  }
}
