import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/shimmer_skeleton.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../../online_music/online_music_provider.dart';
import '../../../online_music/strict_query_relevance_filter.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../onboarding/presentation/auth_session_provider.dart';
import '../../player/presentation/mini_player_bar.dart';
import '../../playlists/presentation/playlist_providers.dart';

class _CachedMoodEntry {
  const _CachedMoodEntry({required this.items, required this.expiresAt});

  final List<OnlineTrackResult> items;
  final DateTime expiresAt;
}

class _MoodCatalogCache {
  static const Duration _ttl = Duration(minutes: 20);
  final Map<String, _CachedMoodEntry> _cache = <String, _CachedMoodEntry>{};

  List<OnlineTrackResult>? get(String key) {
    final _CachedMoodEntry? entry = _cache[key];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) {
      _cache.remove(key);
      return null;
    }
    return entry.items;
  }

  void put(String key, List<OnlineTrackResult> items) {
    _cache[key] = _CachedMoodEntry(
      items: items,
      expiresAt: DateTime.now().add(_ttl),
    );
  }
}

final _MoodCatalogCache _moodCatalogCache = _MoodCatalogCache();

/// Displays an editorial mood / genre song list in Flute's obsidian design
/// system with atmospheric header tinting, collapsing sticky top bar, `Play All`
/// and `Shuffle` pills, and zero auto-play on navigation.
class MoodDetailScreen extends ConsumerStatefulWidget {
  /// Creates a [MoodDetailScreen].
  const MoodDetailScreen({
    super.key,
    required this.account,
    required this.title,
    required this.query,
    required this.accentColor,
    this.subtitle,
  });

  final CloudAccount account;
  final String title;
  final String query;
  final Color accentColor;
  final String? subtitle;

  @override
  ConsumerState<MoodDetailScreen> createState() => _MoodDetailScreenState();
}

class _MoodDetailScreenState extends ConsumerState<MoodDetailScreen> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<double> _headerCollapse = ValueNotifier<double>(0.0);
  late Future<List<OnlineTrackResult>> _songsFuture;

  String get _cacheKey =>
      '${widget.title.toLowerCase().trim()}|${widget.query.toLowerCase().trim()}';

  String get _queueContextId =>
      'mood:${widget.title.toLowerCase().trim().replaceAll(' ', '_')}';

  @override
  void initState() {
    super.initState();
    _songsFuture = _loadMoodSongs();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final double next = ((_scrollController.offset - 128.0) / 56.0).clamp(
      0.0,
      1.0,
    );
    if ((next - _headerCollapse.value).abs() > 0.02) {
      _headerCollapse.value = next;
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _headerCollapse.dispose();
    super.dispose();
  }

  Future<List<OnlineTrackResult>> _loadMoodSongs({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final List<OnlineTrackResult>? cached = _moodCatalogCache.get(_cacheKey);
      if (cached != null) {
        return cached;
      }
    }

    final OnlineMusicProvider provider = ref.read(onlineMusicProvider);
    final OnlineSearchPage page = await provider
        .searchSongs(widget.query, limit: 25)
        .timeout(const Duration(seconds: 6));

    final List<OnlineTrackResult> studioOnly = <OnlineTrackResult>[];
    final Set<String> seen = <String>{};
    for (final OnlineTrackResult item in page.items) {
      if (StrictQueryRelevanceFilter.containsDerivativeKeyword(
        '${item.title} ${item.artist ?? ''}',
      )) {
        continue;
      }
      final String dedupe = StrictQueryRelevanceFilter.dedupeKey(item);
      if (seen.add(dedupe)) {
        studioOnly.add(item);
      }
    }
    final List<OnlineTrackResult> finalItems = studioOnly.isNotEmpty
        ? studioOnly
        : page.items;
    if (finalItems.isNotEmpty) {
      _moodCatalogCache.put(_cacheKey, finalItems);
    }
    return List<OnlineTrackResult>.unmodifiable(finalItems);
  }

  PlayableTrack _toPlayableTrack(OnlineTrackResult item) {
    return PlayableTrack(
      trackId: -((item.remoteId.hashCode.abs() % 100000000) + 1),
      cloudType: widget.account.cloudType,
      remoteFileId: LibraryRepository.onlineRemoteFileId(item),
      title: item.title,
      artist: item.artist,
      album: item.album,
      durationMs: item.durationMs,
      mimeType: 'audio/mp4',
      sourceType: TrackSourceTypes.online,
      sourceProvider: item.providerId,
      sourceUrl: item.encryptedMediaUrl,
      artworkUrl: item.artworkUrl,
      language: item.language,
    );
  }

  Future<Track> _saveForPlaylist(OnlineTrackResult item) async {
    final CloudAccount effectiveAccount = widget.account.id > 0
        ? widget.account
        : (ref.read(authSessionProvider).value ?? widget.account);
    final Track saved = await ref
        .read(libraryRepositoryProvider)
        .addOnlineTrack(
          cloudAccountId: effectiveAccount.id,
          cloudType: effectiveAccount.cloudType,
          track: item,
          inLibrary: false,
        );
    await triggerPlaylistBackupBestEffort(ref, effectiveAccount.cloudType);
    return saved;
  }

  void _retryLoad() {
    setState(() {
      _songsFuture = _loadMoodSongs(forceRefresh: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color canvasColor = theme.scaffoldBackgroundColor;
    final bool isPureBlack = canvasColor == AuroraColors.pitchBlack;
    final bool hasActiveTrack = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack != null),
    );
    final String? activeQueueContextId = ref.watch(
      playbackControllerProvider.select((s) => s.activeQueueContextId),
    );
    final bool isThisMoodActive = activeQueueContextId == _queueContextId;
    final double bottomTailPadding =
        MediaQuery.paddingOf(context).bottom + (hasActiveTrack ? 94.0 : 28.0);

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: SafeArea(
                bottom: false,
                child: FutureBuilder<List<OnlineTrackResult>>(
                  future: _songsFuture,
                  builder: (BuildContext context, AsyncSnapshot<List<OnlineTrackResult>> snap) {
                    final List<OnlineTrackResult> items =
                        snap.data ?? const <OnlineTrackResult>[];
                    final List<PlayableTrack> queue = items
                        .map(_toPlayableTrack)
                        .toList(growable: false);
                    final int totalMs = items.fold<int>(
                      0,
                      (int sum, OnlineTrackResult r) =>
                          sum + (r.durationMs ?? 0),
                    );
                    final String durationText = totalMs > 0
                        ? formatTrackDuration(Duration(milliseconds: totalMs))
                        : '0:00';
                    final String countSubtitle = items.isEmpty
                        ? (widget.subtitle ?? 'Curated mood mix')
                        : '${items.length} ${items.length == 1 ? 'song' : 'songs'} • $durationText';

                    return CustomScrollView(
                      controller: _scrollController,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                      slivers: <Widget>[
                        ValueListenableBuilder<double>(
                          valueListenable: _headerCollapse,
                          builder: (BuildContext context, double t, _) {
                            final Color barBg =
                                Color.lerp(
                                  Colors.transparent,
                                  canvasColor,
                                  t,
                                ) ??
                                canvasColor;
                            return SliverAppBar(
                              pinned: true,
                              expandedHeight: 204,
                              elevation: 0,
                              scrolledUnderElevation: 0,
                              backgroundColor: barBg,
                              leadingWidth: 56,
                              leading: Center(
                                child: AuroraIconCapsule(
                                  tooltip: 'Back',
                                  icon: FluteIcons.back,
                                  onPressed: () => Navigator.of(context).pop(),
                                ),
                              ),
                              title: Opacity(
                                opacity: t,
                                child: Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.studioWhite,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 17,
                                  ),
                                ),
                              ),
                              actions: <Widget>[
                                if (queue.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 12),
                                    child: Center(
                                      child: IgnorePointer(
                                        ignoring: t < 0.25,
                                        child: Opacity(
                                          opacity: t,
                                          child: _MoodPinnedPlayPauseButton(
                                            queue: queue,
                                            queueContextId: _queueContextId,
                                            isThisMoodActive: isThisMoodActive,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                              flexibleSpace: FlexibleSpaceBar(
                                collapseMode: CollapseMode.parallax,
                                background: Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    if (!isPureBlack)
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: RadialGradient(
                                            center: const Alignment(
                                              -0.35,
                                              -0.55,
                                            ),
                                            radius: 1.35,
                                            colors: <Color>[
                                              widget.accentColor.withValues(
                                                alpha: 0.56,
                                              ),
                                              Color.lerp(
                                                widget.accentColor,
                                                canvasColor,
                                                0.68,
                                              )!,
                                              canvasColor,
                                            ],
                                            stops: const <double>[
                                              0.0,
                                              0.52,
                                              1.0,
                                            ],
                                          ),
                                        ),
                                      ),
                                    Positioned.fill(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: <Color>[
                                              Colors.transparent,
                                              canvasColor.withValues(
                                                alpha: 0.94,
                                              ),
                                            ],
                                            stops: const <double>[0.45, 1.0],
                                          ),
                                        ),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        kToolbarHeight + 16,
                                        20,
                                        16,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: <Widget>[
                                          Text(
                                            widget.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AuroraColors.studioWhite,
                                              fontSize: 26,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: -0.7,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            countSubtitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AuroraColors.coolGrey,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w500,
                                              fontFeatures:
                                                  tabularNumericFeatures,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        if (queue.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                            sliver: SliverToBoxAdapter(
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: _MoodHeroPlayButton(
                                      queue: queue,
                                      queueContextId: _queueContextId,
                                      isThisMoodActive: isThisMoodActive,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Consumer(
                                      builder:
                                          (
                                            BuildContext context,
                                            WidgetRef widgetRef,
                                            _,
                                          ) {
                                            final bool shuffleOn = widgetRef
                                                .watch(
                                                  playbackControllerProvider
                                                      .select(
                                                        (s) => s.shuffleEnabled,
                                                      ),
                                                );
                                            return AuroraGlassButton(
                                              label: shuffleOn
                                                  ? 'Shuffled'
                                                  : 'Shuffle',
                                              icon: FluteIcons.shuffle,
                                              isActive: shuffleOn,
                                              onPressed: () {
                                                HapticFeedback.selectionClick();
                                                widgetRef
                                                    .read(
                                                      playbackControllerProvider
                                                          .notifier,
                                                    )
                                                    .toggleShuffle();
                                              },
                                            );
                                          },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (snap.connectionState == ConnectionState.waiting)
                          const SliverToBoxAdapter(
                            child: TrackRowSkeletonList(),
                          )
                        else if (snap.hasError)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                            sliver: SliverToBoxAdapter(
                              child: AuroraGlassCard(
                                padding: const EdgeInsets.all(22),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Text(
                                      'Could not load songs right now',
                                      style: TextStyle(
                                        color: AuroraColors.studioWhite,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 6),
                                    const Text(
                                      'Check your internet connection and try again.',
                                      style: TextStyle(
                                        color: AuroraColors.mutedSlate,
                                        fontSize: 13,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 14),
                                    AuroraGlassButton(
                                      compact: true,
                                      expand: false,
                                      label: 'Retry',
                                      onPressed: _retryLoad,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else if (items.isEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                            sliver: SliverToBoxAdapter(
                              child: AuroraGlassCard(
                                padding: const EdgeInsets.all(22),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Text(
                                      'No songs found for this mood',
                                      style: TextStyle(
                                        color: AuroraColors.studioWhite,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 14),
                                    AuroraGlassButton(
                                      compact: true,
                                      expand: false,
                                      label: 'Retry',
                                      onPressed: _retryLoad,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              0,
                              16,
                              bottomTailPadding,
                            ),
                            sliver: SliverFixedExtentList(
                              itemExtent: 74,
                              delegate: SliverChildBuilderDelegate((
                                BuildContext context,
                                int i,
                              ) {
                                final OnlineTrackResult item = items[i];
                                return RepaintBoundary(
                                  key: ValueKey<String>(
                                    'mood-${item.providerId}-${item.remoteId}-$i',
                                  ),
                                  child: _MoodSongRow(
                                    item: item,
                                    playable: queue[i],
                                    durationText: formatTrackDuration(
                                      item.durationMs == null
                                          ? null
                                          : Duration(
                                              milliseconds: item.durationMs!,
                                            ),
                                    ),
                                    onPlay: () {
                                      HapticFeedback.selectionClick();
                                      unawaited(
                                        ref
                                            .read(
                                              playbackControllerProvider
                                                  .notifier,
                                            )
                                            .playTracks(
                                              queue,
                                              startIndex: i,
                                              seedRelatedRadio: false,
                                              queueContextId: _queueContextId,
                                            ),
                                      );
                                    },
                                    onAddToPlaylist: () async {
                                      final Track saved =
                                          await _saveForPlaylist(item);
                                      if (!context.mounted) return;
                                      await showAddToPlaylistSheet(
                                        context,
                                        ref,
                                        tracks: <Track>[saved],
                                        cloudType: widget.account.cloudType,
                                      );
                                    },
                                    onPlayNext: () async {
                                      await ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .playNext(queue[i]);
                                      if (context.mounted) {
                                        showTopFloatingPill(
                                          context,
                                          message:
                                              'Playing "${item.title}" next',
                                          icon: Icons.playlist_play_rounded,
                                        );
                                      }
                                    },
                                    onAddToQueue: () async {
                                      await ref
                                          .read(
                                            playbackControllerProvider.notifier,
                                          )
                                          .addToQueue(queue[i]);
                                      if (context.mounted) {
                                        showTopFloatingPill(
                                          context,
                                          message:
                                              'Added "${item.title}" to queue',
                                          icon: FluteIcons.playlistAdd,
                                        );
                                      }
                                    },
                                  ),
                                );
                              }, childCount: items.length),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
            const StatusBarScrollScrim(),
            if (hasActiveTrack)
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.paddingOf(context).bottom + 10,
                child: const MiniPlayerBar(),
              ),
          ],
        ),
      ),
    );
  }
}

class _MoodHeroPlayButton extends ConsumerWidget {
  const _MoodHeroPlayButton({
    required this.queue,
    required this.queueContextId,
    required this.isThisMoodActive,
  });

  final List<PlayableTrack> queue;
  final String queueContextId;
  final bool isThisMoodActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.isPlaying),
    );
    final bool showPause = isThisMoodActive && isPlaying;
    return RepaintBoundary(
      child: AuroraAccentButton(
        label: showPause ? 'Pause' : 'Play All',
        icon: showPause ? FluteIcons.pause : FluteIcons.play,
        onPressed: () {
          HapticFeedback.selectionClick();
          final PlaybackController ctrl = ref.read(
            playbackControllerProvider.notifier,
          );
          if (isThisMoodActive) {
            unawaited(ctrl.togglePlayPause());
          } else {
            unawaited(
              ctrl.playTracks(
                queue,
                startIndex: 0,
                seedRelatedRadio: false,
                queueContextId: queueContextId,
              ),
            );
          }
        },
      ),
    );
  }
}

class _MoodPinnedPlayPauseButton extends ConsumerWidget {
  const _MoodPinnedPlayPauseButton({
    required this.queue,
    required this.queueContextId,
    required this.isThisMoodActive,
  });

  final List<PlayableTrack> queue;
  final String queueContextId;
  final bool isThisMoodActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool isPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.isPlaying),
    );
    final bool showPause = isThisMoodActive && isPlaying;
    return RepaintBoundary(
      child: AuroraSpringPressable(
        pressedScale: 0.92,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => HapticFeedback.selectionClick(),
          child: Material(
            color: AuroraColors.studioWhite,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                final PlaybackController ctrl = ref.read(
                  playbackControllerProvider.notifier,
                );
                if (isThisMoodActive) {
                  unawaited(ctrl.togglePlayPause());
                } else {
                  unawaited(
                    ctrl.playTracks(
                      queue,
                      startIndex: 0,
                      seedRelatedRadio: false,
                      queueContextId: queueContextId,
                    ),
                  );
                }
              },
              child: SizedBox(
                width: 36,
                height: 36,
                child: Center(
                  child: MorphingPlayPauseIcon(
                    isPlaying: showPause,
                    size: 20,
                    color: AuroraColors.studioCanvas,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoodSongRow extends ConsumerWidget {
  const _MoodSongRow({
    required this.item,
    required this.playable,
    required this.durationText,
    required this.onPlay,
    required this.onAddToPlaylist,
    required this.onPlayNext,
    required this.onAddToQueue,
  });

  final OnlineTrackResult item;
  final PlayableTrack playable;
  final String durationText;
  final VoidCallback onPlay;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onPlayNext;
  final VoidCallback onAddToQueue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ({String? remoteFileId, bool isPlaying}) state = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          remoteFileId: s.currentTrack?.remoteFileId,
          isPlaying: s.isPlaying,
        ),
      ),
    );
    final bool isActive = state.remoteFileId == playable.remoteFileId;
    final String artist = item.artist?.trim() ?? '';
    final String sub = artist.isNotEmpty
        ? '$artist • $durationText'
        : durationText;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: isActive
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPlay,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: <Widget>[
                Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    OnlineTrackArtwork(
                      artworkUrl: item.artworkUrl,
                      size: 52,
                      borderRadius: 8,
                    ),
                    if (isActive)
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Center(
                          child: AnimatedMiniEqualizer(
                            isPlaying: state.isPlaying,
                            size: 16,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AuroraColors.studioWhite,
                          fontSize: 15,
                          fontWeight: isActive
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.coolGrey,
                          fontSize: 13,
                          fontFeatures: tabularNumericFeatures,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Add to Playlists or Favorites',
                  visualDensity: VisualDensity.compact,
                  onPressed: onAddToPlaylist,
                  icon: const Icon(
                    FluteIcons.addCircle,
                    color: AuroraColors.coolGrey,
                    size: 22,
                  ),
                ),
                IconButton(
                  tooltip: 'More options',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _showRowActions(context),
                  icon: const Icon(
                    FluteIcons.more,
                    color: AuroraColors.coolGrey,
                    size: 20,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showRowActions(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetCtx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ListTile(
              leading: OnlineTrackArtwork(
                artworkUrl: item.artworkUrl,
                size: 42,
                borderRadius: 8,
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                item.artist?.trim().isNotEmpty == true
                    ? item.artist!.trim()
                    : 'Song',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.playlist_play_rounded),
              title: const Text('Play Next'),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onPlayNext();
              },
            ),
            ListTile(
              leading: const Icon(FluteIcons.playlistAdd),
              title: const Text('Add to Queue'),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onAddToQueue();
              },
            ),
            ListTile(
              leading: const Icon(FluteIcons.addCircle),
              title: const Text('Add to Playlists or Favorites'),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onAddToPlaylist();
              },
            ),
          ],
        ),
      ),
    );
  }
}
