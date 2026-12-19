import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/audio_preview_service.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/user_taste_profile_service.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../library/presentation/library_providers.dart';
import '../../playlists/presentation/playlist_detail_screen.dart';
import '../../playlists/presentation/playlist_providers.dart';
import '../../search/presentation/search_providers.dart';
import '../../settings/presentation/settings_screen.dart';

/// 60/120fps sliver-driven Home screen featuring time-of-day greeting,
/// Drive Synced indicator, 1-tap Search bar, 2x3 Quick-Pick Grid,
/// Mood / Vibe quick-launch chips, and "Jump Back In" horizontal carousel.
class HomeScreen extends ConsumerStatefulWidget {
  /// Creates a [HomeScreen].
  const HomeScreen({
    super.key,
    required this.account,
    required this.onOpenSearch,
    required this.onOpenLibrary,
    this.scrollToTopTrigger,
  });

  final CloudAccount account;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenLibrary;
  final ValueListenable<int>? scrollToTopTrigger;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static const List<({String label, String query, IconData icon})>
  _moodVibes = <({String label, String query, IconData icon})>[
    (label: 'Chill', query: 'chill lo-fi acoustic', icon: FluteIcons.flower),
    (
      label: 'Workout',
      query: 'workout upbeat pump',
      icon: FluteIcons.exercise,
    ),
    (
      label: 'Late Night',
      query: 'late night midnight',
      icon: FluteIcons.moon,
    ),
    (label: 'Melody', query: 'romantic melody', icon: FluteIcons.musicNote),
    (label: 'Party', query: 'party dance hits', icon: FluteIcons.celebrate),
    (
      label: 'Focus',
      query: 'focus instrumental',
      icon: FluteIcons.headphones,
    ),
  ];

  final ScrollController _scrollController = ScrollController();
  String? _loadingMoodLabel;
  String _lastPrewarmSignature = '';
  String? _tasteSignature;
  UserTasteProfile? _cachedTasteProfile;
  StreamSubscription<void>? _queueReplacedSubscription;

  @override
  void initState() {
    super.initState();
    widget.scrollToTopTrigger?.addListener(_scrollToTop);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _queueReplacedSubscription = ref
          .read(playbackControllerProvider.notifier)
          .queueReplacedStream
          .listen((_) {
            if (!mounted) return;
            showTopFloatingPill(
              context,
              message: 'Queue replaced',
              icon: FluteIcons.playlist,
              actionLabel: 'Undo',
              duration: const Duration(seconds: 5),
              onAction: () {
                unawaited(
                  ref
                      .read(playbackControllerProvider.notifier)
                      .restorePreviousQueue(),
                );
              },
            );
          });
    });
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollToTopTrigger != widget.scrollToTopTrigger) {
      oldWidget.scrollToTopTrigger?.removeListener(_scrollToTop);
      widget.scrollToTopTrigger?.addListener(_scrollToTop);
    }
  }

  @override
  void dispose() {
    unawaited(_queueReplacedSubscription?.cancel());
    widget.scrollToTopTrigger?.removeListener(_scrollToTop);
    _scrollController.dispose();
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

  String _timeGreeting() {
    final int hour = DateTime.now().hour;
    if (hour < 12) {
      return 'Good Morning';
    }
    if (hour < 17) {
      return 'Good Afternoon';
    }
    return 'Good Evening';
  }

  String _relativePlayedTime(DateTime? playedAt) {
    if (playedAt == null) return '';
    final Duration age = DateTime.now().difference(playedAt);
    if (age.inMinutes < 1) return 'Just now';
    if (age.inHours < 1) return '${age.inMinutes}m ago';
    if (age.inDays < 1) return '${age.inHours}h ago';
    if (age.inDays == 1) return 'Yesterday';
    if (age.inDays < 7) return '${age.inDays}d ago';
    return '${playedAt.month}/${playedAt.day}/${playedAt.year}';
  }

  Future<void> _openListeningHistory(List<Track> tracks) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (BuildContext sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.72,
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'Listening History',
                        style: Theme.of(sheetContext).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close history',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(FluteIcons.close),
                    ),
                  ],
                ),
              ),
              if (tracks.isEmpty)
                Expanded(
                  child: Center(
                    child: Text(
                      'Your recently played tracks will appear here.',
                      style: Theme.of(sheetContext).textTheme.bodyMedium,
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: tracks.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 4),
                    itemBuilder: (BuildContext context, int index) {
                      final Track track = tracks[index];
                      return Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            unawaited(
                              ref
                                  .read(playbackControllerProvider.notifier)
                                  .playDriftTracks(
                                    tracks,
                                    startIndex: index,
                                    expectedTrackId: track.id,
                                    queueContextId: 'history',
                                  ),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: Row(
                              children: <Widget>[
                                OnlineTrackArtwork(
                                  artworkUrl: track.artworkUrl,
                                  size: 46,
                                  borderRadius: 8,
                                  cacheSize: 128,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        track.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        track.artist?.trim().isNotEmpty == true
                                            ? track.artist!.trim()
                                            : 'Unknown artist',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _relativePlayedTime(track.lastPlayedAt),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _launchMoodMix(String label, String query) async {
    if (_loadingMoodLabel != null) {
      return;
    }
    setState(() => _loadingMoodLabel = label);
    try {
      final OnlineSearchPage page = await ref
          .read(onlineMusicProvider)
          .searchSongs(query, limit: 20);
      if (!mounted) {
        return;
      }
      if (page.items.isEmpty) {
        showTopFloatingPill(
          context,
          message: 'No "$label" mix tracks available right now',
          isError: true,
        );
        return;
      }
      final List<PlayableTrack> queue = page.items
          .map(
            (OnlineTrackResult item) => onlineResultToPlayableTrack(
              item,
              cloudType: widget.account.cloudType,
            ),
          )
          .toList(growable: false);
      await ref.read(playbackControllerProvider.notifier).playTracks(queue);
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Playing $label Mix',
          icon: FluteIcons.waveform,
        );
      }
    } on OnlineMusicException catch (error) {
      if (mounted) {
        showTopFloatingPill(context, message: error.message, isError: true);
      }
    } catch (error) {
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Could not start $label mix: $error',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingMoodLabel = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<PlaylistSummary> playlists =
        ref.watch(playlistsStreamProvider).value ?? const <PlaylistSummary>[];
    final List<Track> allTracks =
        ref.watch(allAccountTracksProvider(widget.account.id)).value ??
        const <Track>[];
    final List<Track> recentTracks =
        ref.watch(recentlyPlayedTracksProvider(widget.account.id)).value ??
        const <Track>[];
    final List<Track> mostPlayedTracks =
        ref.watch(mostPlayedTracksProvider(widget.account.id)).value ??
        const <Track>[];
    final bool isCloudMode = widget.account.cloudType.isCloud;
    final String tasteSignature = allTracks
        .map(
          (Track track) =>
              '${track.id}:${track.artist}:${track.title}:${track.isFavorite}:${track.excludedFromTaste}',
        )
        .join('|');
    if (_tasteSignature != tasteSignature || _cachedTasteProfile == null) {
      _tasteSignature = tasteSignature;
      _cachedTasteProfile = UserTasteProfile.fromTracks(allTracks);
    }
    final UserTasteProfile tasteProfile = _cachedTasteProfile!;
    final String? tasteSeed = tasteProfile.primaryArtist;
    final List<({String label, String query, IconData icon})> moodVibes =
        tasteProfile.isNewListener ||
            (tasteSeed == null && tasteProfile.preferredLanguages.isEmpty)
        ? _moodVibes
        : _moodVibes
              .map(
                (vibe) => (
                  label: vibe.label,
                  query: <String>[
                    ?tasteSeed,
                    if (tasteProfile.preferredLanguages.isNotEmpty)
                      tasteProfile.preferredLanguages.first,
                    vibe.label.toLowerCase(),
                  ].join(' '),
                  icon: vibe.icon,
                ),
              )
              .toList(growable: false);
    final bool hasMiniPlayer = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack != null),
    );
    final double bottomPadding =
        (hasMiniPlayer ? 156.0 : 90.0) +
        MediaQuery.viewInsetsOf(context).bottom;

    final List<Track> tasteFilteredRecent = recentTracks
        .where(
          (Track t) =>
              !t.excludedFromTaste && !LibraryRepository.isTrackSnoozed(t),
        )
        .toList(growable: false);

    final List<_QuickPickItem> quickPicks = _buildQuickPicks(
      playlists: playlists,
      recentTracks: tasteFilteredRecent,
      allTracks: allTracks,
    );

    final List<Track> speedDialTracks =
        (tasteFilteredRecent.isNotEmpty ? tasteFilteredRecent : allTracks)
            .where((Track t) => !LibraryRepository.isTrackSnoozed(t))
            .take(9)
            .toList(growable: false);

    final List<Track> prewarmCandidates = speedDialTracks
        .where((Track t) => t.sourceType == TrackSourceTypes.online)
        .take(2)
        .toList(growable: false);
    if (prewarmCandidates.isNotEmpty) {
      final String signature = prewarmCandidates
          .map((Track t) => '${t.id}:${t.remoteFileId}')
          .join('|');
      if (signature != _lastPrewarmSignature) {
        _lastPrewarmSignature = signature;
        final List<PlayableTrack> toWarm = prewarmCandidates
            .map(PlayableTrack.fromTrack)
            .toList(growable: false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref
                .read(playbackControllerProvider.notifier)
                .prewarmTracks(toWarm, maxCount: 2);
          }
        });
      }
    }

    final List<Track> heavyRotationTracks = mostPlayedTracks
        .where(
          (Track t) =>
              t.playCount > 0 &&
              !t.excludedFromTaste &&
              !LibraryRepository.isTrackSnoozed(t),
        )
        .take(10)
        .toList(growable: false);

    final List<_JumpBackItem> jumpBackItems = _buildJumpBackItems(
      recentTracks: tasteFilteredRecent,
      playlists: playlists,
      allTracks: allTracks,
    );

    List<Widget> buildJumpBackSlivers({required double bottomGap}) {
      return <Widget>[
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: <Widget>[
                const Expanded(
                  child: Text(
                    'Jump back in',
                    style: TextStyle(
                      color: AuroraColors.studioWhite,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: widget.onOpenLibrary,
                  child: const Text(
                    'Vault',
                    style: TextStyle(
                      color: AuroraColors.coolGrey,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (jumpBackItems.isEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottomGap),
            sliver: SliverToBoxAdapter(
              child: AuroraGlassCard(
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: const <Widget>[
                    Text(
                      'Your listening mixes appear here',
                      style: TextStyle(
                        color: AuroraColors.crispLight,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Tap any Mood Vibe above, search online songs, or upload tracks into your Drive Vault.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.only(bottom: bottomGap),
            sliver: SliverToBoxAdapter(
              child: SizedBox(
                height: 214,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  addAutomaticKeepAlives: false,
                  scrollCacheExtent: const ScrollCacheExtent.pixels(400),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: jumpBackItems.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (BuildContext context, int index) {
                    final _JumpBackItem entry = jumpBackItems[index];
                    return RepaintBoundary(
                      child: GestureDetector(
                        onLongPressStart: entry.track == null
                            ? null
                            : (_) {
                                HapticFeedback.selectionClick();
                                ref
                                    .read(audioPreviewServiceProvider)
                                    .startPreviewDrift(entry.track!);
                              },
                        onLongPressEnd: entry.track == null
                            ? null
                            : (_) {
                                ref
                                    .read(audioPreviewServiceProvider)
                                    .stopPreview();
                              },
                        onLongPressCancel: entry.track == null
                            ? null
                            : () {
                                ref
                                    .read(audioPreviewServiceProvider)
                                    .stopPreview();
                              },
                        child: _JumpBackCard(
                          item: entry,
                          onTap: () => _handleJumpBackTap(entry),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ];
    }

    final List<Widget> children = <Widget>[
      SafeArea(
        bottom: false,
        child: CustomScrollView(
          controller: _scrollController,
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          slivers: <Widget>[
            // Fixed-flow header keeps the greeting, account label, and avatar
            // together above the scroll content at every scroll offset.
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 16),
                child: SizedBox(
                  height: 62,
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              _timeGreeting(),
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
                              isCloudMode ? 'Personal Cloud' : 'Device Mode',
                              style: const TextStyle(
                                color: AuroraColors.coolGrey,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      AuroraIconCapsule(
                        tooltip: 'Listening History',
                        icon: FluteIcons.history,
                        size: 40,
                        iconSize: 21,
                        onPressed: () => _openListeningHistory(recentTracks),
                      ),
                      const SizedBox(width: 8),
                      AuroraIconCapsule(
                        tooltip: 'Account & Settings',
                        icon: FluteIcons.user,
                        size: 40,
                        iconSize: 24,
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
              ),
            ),

            // 1-Tap Frosted Liquid Glass Search Entry Pill
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              sliver: SliverToBoxAdapter(
                child: AuroraSpringPressable(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.09),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                        width: 0.85,
                      ),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: widget.onOpenSearch,
                        child: const SizedBox(
                          height: 48,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  FluteIcons.search,
                                  color: AuroraColors.coolGrey,
                                  size: 20,
                                ),
                                SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Search songs, movies, or paste link...',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AuroraColors.coolGrey,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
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
            ),

            // Full-Width Continue Listening Hero Card (Exact-Second Resume)
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverToBoxAdapter(child: _ContinueListeningCard()),
            ),

            // 2x3 Speed Dial / Quick Picks Grid
            if (quickPicks.isNotEmpty) ...<Widget>[
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 2, 16, 10),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    'Quick picks',
                    style: TextStyle(
                      color: AuroraColors.studioWhite,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverGrid.builder(
                  addAutomaticKeepAlives: false,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    mainAxisExtent: 60,
                  ),
                  itemCount: quickPicks.length,
                  itemBuilder: (BuildContext context, int index) {
                    final _QuickPickItem item = quickPicks[index];
                    return RepaintBoundary(
                      child: _QuickPickTile(
                        item: item,
                        onTap: () => _handleQuickPickTap(item),
                      ),
                    );
                  },
                ),
              ),
            ],

            // Mood & Vibe Cards
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Expanded(
                          child: Text(
                            'Explore moods',
                            style: TextStyle(
                              color: AuroraColors.studioWhite,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            mainAxisExtent: 66,
                          ),
                      itemCount: moodVibes.length,
                      itemBuilder: (BuildContext context, int i) {
                        final vibe = moodVibes[i];
                        final bool busy = _loadingMoodLabel == vibe.label;
                        final Color surface = Theme.of(context)
                            .colorScheme
                            .surface;
                        final Color primary = Theme.of(context)
                            .colorScheme
                            .primary;
                        final Color secondary = Theme.of(context)
                            .colorScheme
                            .secondary;
                        final Color moodAccent = switch (i % 6) {
                          0 => primary,
                          1 => secondary,
                          2 => Color.lerp(primary, secondary, 0.35)!,
                          3 => Color.lerp(primary, secondary, 0.68)!,
                          4 => Color.lerp(secondary, primary, 0.28)!,
                          _ => Color.lerp(primary, surface, 0.48)!,
                        };
                        final List<Color> gradientColors = <Color>[
                          Color.lerp(surface, moodAccent, 0.40)!,
                          Color.lerp(surface, moodAccent, 0.22)!,
                        ];
                        return AuroraSpringPressable(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: gradientColors,
                                ),
                              ),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () =>
                                      _launchMoodMix(vibe.label, vibe.query),
                                  child: Stack(
                                    children: <Widget>[
                                      Positioned(
                                        right: -8,
                                        bottom: -10,
                                        child: Transform.rotate(
                                          angle: 0.30,
                                          child: Container(
                                            width: 44,
                                            height: 44,
                                            decoration: BoxDecoration(
                                              color: Colors.white.withValues(
                                                alpha: 0.16,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Icon(
                                              busy
                                                  ? FluteIcons.hourglass
                                                  : vibe.icon,
                                              size: 22,
                                              color: Colors.white.withValues(
                                                alpha: 0.72,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 13,
                                          vertical: 12,
                                        ),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              right: 28,
                                            ),
                                            child: Text(
                                              vibe.label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w800,
                                                fontSize: 15,
                                                letterSpacing: -0.2,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),

            if (speedDialTracks.length >= 3) ...<Widget>[
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 2, 16, 10),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    'Speed dial',
                    style: TextStyle(
                      color: AuroraColors.studioWhite,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                sliver: SliverGrid.builder(
                  addAutomaticKeepAlives: false,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.92,
                  ),
                  itemCount: speedDialTracks.length,
                  itemBuilder: (BuildContext context, int i) {
                    final Track t = speedDialTracks[i];
                    return RepaintBoundary(
                      child: AuroraSpringPressable(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ref
                                .read(playbackControllerProvider.notifier)
                                .playDriftTracks(
                                  speedDialTracks,
                                  startIndex: i,
                                  expectedTrackId: t.id,
                                );
                          },
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                OnlineTrackArtwork(
                                  artworkUrl: t.artworkUrl,
                                  size: 120,
                                  borderRadius: 8,
                                  cacheSize: 196,
                                ),
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: Container(
                                    padding: const EdgeInsets.fromLTRB(
                                      6,
                                      14,
                                      6,
                                      6,
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: <Color>[
                                          Colors.transparent,
                                          Colors.black.withValues(alpha: 0.80),
                                        ],
                                      ),
                                    ),
                                    child: Text(
                                      t.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],

            ...buildJumpBackSlivers(
              bottomGap: heavyRotationTracks.isEmpty ? bottomPadding : 22,
            ),

            if (heavyRotationTracks.isNotEmpty) ...<Widget>[
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    'Heavy rotation',
                    style: TextStyle(
                      color: AuroraColors.studioWhite,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: bottomPadding),
                sliver: SliverToBoxAdapter(
                  child: SizedBox(
                    height: 214,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      addAutomaticKeepAlives: false,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(400),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: heavyRotationTracks.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 14),
                      itemBuilder: (BuildContext context, int index) {
                        final Track track = heavyRotationTracks[index];
                        final _JumpBackItem entry = _JumpBackItem(
                          title: track.title,
                          subtitle:
                              '${track.playCount} ${track.playCount == 1 ? 'play' : 'plays'}',
                          artworkUrls:
                              track.artworkUrl?.trim().isNotEmpty == true
                              ? <String>[track.artworkUrl!.trim()]
                              : const <String>[],
                          track: track,
                        );
                        return RepaintBoundary(
                          child: _JumpBackCard(
                            item: entry,
                            onTap: () => _handleJumpBackTap(entry),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ];

    return children.single;
  }

  List<_QuickPickItem> _buildQuickPicks({
    required List<PlaylistSummary> playlists,
    required List<Track> recentTracks,
    required List<Track> allTracks,
  }) {
    final List<_QuickPickItem> items = <_QuickPickItem>[];
    for (final PlaylistSummary summary in playlists) {
      items.add(
        _QuickPickItem(
          title: summary.playlist.name,
          artworkUrl: summary.previewArtworkUrls.isNotEmpty
              ? summary.previewArtworkUrls.first
              : null,
          playlist: summary,
        ),
      );
      if (items.length >= 2) {
        break;
      }
    }
    final List<Track> rankedTracks = <Track>[...recentTracks, ...allTracks]
      ..sort((Track a, Track b) {
        final int favoriteOrder = (b.isFavorite ? 1 : 0).compareTo(
          a.isFavorite ? 1 : 0,
        );
        if (favoriteOrder != 0) return favoriteOrder;
        final int playsOrder = b.playCount.compareTo(a.playCount);
        if (playsOrder != 0) return playsOrder;
        return (b.lastPlayedAt ?? b.addedAt).compareTo(
          a.lastPlayedAt ?? a.addedAt,
        );
      });
    final Iterable<Track> trackPool = rankedTracks;
    final Set<int> seenTrackIds = <int>{};
    for (final Track t in trackPool) {
      if (seenTrackIds.add(t.id)) {
        items.add(
          _QuickPickItem(
            title: t.title,
            artworkUrl: t.sourceType == TrackSourceTypes.online
                ? t.artworkUrl
                : null,
            track: t,
          ),
        );
      }
      if (items.length >= 4) {
        break;
      }
    }
    return items.take(4).toList(growable: false);
  }

  List<_JumpBackItem> _buildJumpBackItems({
    required List<Track> recentTracks,
    required List<PlaylistSummary> playlists,
    required List<Track> allTracks,
  }) {
    final List<_JumpBackItem> items = <_JumpBackItem>[];
    for (final PlaylistSummary summary in playlists.take(4)) {
      items.add(
        _JumpBackItem(
          title: summary.playlist.name,
          subtitle: '${summary.trackCount} songs',
          artworkUrls: summary.previewArtworkUrls,
          playlist: summary,
        ),
      );
    }
    final Iterable<Track> tracks = recentTracks.isNotEmpty
        ? recentTracks
        : allTracks;
    for (final Track t in tracks.take(8)) {
      items.add(
        _JumpBackItem(
          title: t.title,
          subtitle: t.artist?.trim().isNotEmpty == true
              ? t.artist!.trim()
              : (t.sourceType == TrackSourceTypes.cloud
                    ? 'Drive Vault'
                    : 'Stream'),
          artworkUrls: t.artworkUrl?.trim().isNotEmpty == true
              ? <String>[t.artworkUrl!.trim()]
              : const <String>[],
          track: t,
        ),
      );
    }
    return items;
  }

  Future<void> _handleQuickPickTap(_QuickPickItem item) async {
    if (item.track != null) {
      final PlaybackController playback = ref.read(
        playbackControllerProvider.notifier,
      );
      await playback.playDriftTracks(<Track>[item.track!]);
      return;
    }
    if (item.playlist != null && mounted) {
      // Quick Picks Playlist tiles strictly open PlaylistDetailScreen without
      // interrupting or replacing any currently playing audio.
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaylistDetailScreen(
            playlistId: item.playlist!.playlist.id,
            account: widget.account,
          ),
        ),
      );
    }
  }

  Future<void> _handleJumpBackTap(_JumpBackItem item) async {
    if (item.playlist != null) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlaylistDetailScreen(
            playlistId: item.playlist!.playlist.id,
            account: widget.account,
          ),
        ),
      );
      return;
    }
    if (item.track != null) {
      final PlaybackController playback = ref.read(
        playbackControllerProvider.notifier,
      );
      await playback.playDriftTracks(<Track>[item.track!]);
    }
  }
}

class _QuickPickItem {
  const _QuickPickItem({
    required this.title,
    this.artworkUrl,
    this.track,
    this.playlist,
  });

  final String title;
  final String? artworkUrl;
  final Track? track;
  final PlaylistSummary? playlist;
}

class _ContinueListeningCard extends ConsumerWidget {
  const _ContinueListeningCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resume = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          track: s.currentTrack,
          duration: s.duration,
          isPlaying: s.isPlaying,
        ),
      ),
    );
    final PlayableTrack? track = resume.track;
    if (track == null) {
      return const SizedBox.shrink();
    }

    final int totalMs =
        resume.duration?.inMilliseconds ?? track.durationMs ?? 0;

    return RepaintBoundary(
      child: AuroraSpringPressable(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Stack(
            children: <Widget>[
              if (track.artworkUrl?.trim().isNotEmpty == true)
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Opacity(
                      opacity: 0.16,
                      child: OnlineTrackArtwork(
                        artworkUrl: track.artworkUrl,
                        size: 180,
                        borderRadius: 0,
                        cacheSize: 160,
                      ),
                    ),
                  ),
                ),
              CustomPaint(
                foregroundPainter: const AuroraSpecularBorderPainter(
                  borderRadius: 20,
                  strokeWidth: 1.0,
                  topAlpha: 0.26,
                  midAlpha: 0.08,
                  bottomAlpha: 0.14,
                ),
                child: Material(
                  color: Theme.of(context).colorScheme.surface
                      .withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(20),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      ref
                          .read(playbackControllerProvider.notifier)
                          .togglePlayPause();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: 0.45,
                                      ),
                                      blurRadius: 10,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: OnlineTrackArtwork(
                                  artworkUrl: track.artworkUrl,
                                  size: 98,
                                  borderRadius: 14,
                                  cacheSize: 196,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      'Continue listening',
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    MarqueeText(
                                      track.title,
                                      style: const TextStyle(
                                        color: AuroraColors.crispLight,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15.5,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    _ContinueListeningPosition(
                                      artist: track.artist,
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      children: <Widget>[
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            gradient: AuroraColors
                                                .auroraAccentGradient,
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            boxShadow: <BoxShadow>[
                                              BoxShadow(
                                                color: Colors.white.withValues(
                                                  alpha: 0.18,
                                                ),
                                                blurRadius: 10,
                                                offset: const Offset(0, 3),
                                              ),
                                            ],
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: <Widget>[
                                              Icon(
                                                resume.isPlaying
                                                    ? FluteIcons.pause
                                                    : FluteIcons.play,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onPrimary,
                                                size: 16,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                resume.isPlaying
                                                    ? 'Playing'
                                                    : 'Resume',
                                                style: TextStyle(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .onPrimary,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (totalMs > 0) ...<Widget>[
                            const SizedBox(height: 12),
                            _ContinueListeningProgress(totalMs: totalMs),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContinueListeningPosition extends ConsumerWidget {
  const _ContinueListeningPosition({required this.artist});

  final String? artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((s) => s.position),
    );
    final String name = artist?.trim() ?? '';
    return Text(
      name.isNotEmpty
          ? '$name • ${formatTrackDuration(position)}'
          : 'Resume at ${formatTrackDuration(position)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: AuroraColors.mutedSlate,
        fontSize: 12,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
  }
}

class _ContinueListeningProgress extends ConsumerWidget {
  const _ContinueListeningProgress({required this.totalMs});

  final int totalMs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((s) => s.position),
    );
    final double ratio = totalMs > 0
        ? (position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: LinearProgressIndicator(
        value: ratio,
        minHeight: 3.5,
        backgroundColor: Colors.white.withValues(alpha: 0.14),
        valueColor: AlwaysStoppedAnimation<Color>(
          Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _QuickPickTile extends StatelessWidget {
  const _QuickPickTile({required this.item, required this.onTap});

  final _QuickPickItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isPlaylist = item.playlist != null;
    final int posMs = item.playlist?.playlist.lastPlayedPositionMs ?? 0;
    final bool hasResumeBar = isPlaylist && posMs > 0;
    return AuroraSpringPressable(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.09),
            width: 0.8,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Column(
              children: <Widget>[
                Expanded(
                  child: Row(
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: const BorderRadius.horizontal(
                          left: Radius.circular(14),
                        ),
                        child: SizedBox(
                          width: 60,
                          height: 60,
                          child: Stack(
                            fit: StackFit.expand,
                            children: <Widget>[
                              OnlineTrackArtwork(
                                artworkUrl: item.artworkUrl,
                                size: 60,
                                borderRadius: 0,
                                fallbackChild: Container(
                                  width: 60,
                                  height: 60,
                                  color: Theme.of(context).colorScheme.surface,
                                  child: Icon(
                                    isPlaylist
                                        ? FluteIcons.playlist
                                        : FluteIcons.musicNote,
                                    size: 22,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.centerLeft,
                                      end: Alignment.centerRight,
                                      colors: <Color>[
                                        Colors.transparent,
                                        Color(0x8E000000),
                                        Color(0xE0000000),
                                      ],
                                      stops: <double>[0, 0.55, 1],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.studioWhite,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              height: 1.15,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasResumeBar)
                  SizedBox(
                    height: 2.5,
                    width: double.infinity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        ColoredBox(color: Colors.white.withValues(alpha: 0.16)),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: 0.42,
                          child: ColoredBox(
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _JumpBackItem {
  const _JumpBackItem({
    required this.title,
    required this.subtitle,
    required this.artworkUrls,
    this.track,
    this.playlist,
  });

  final String title;
  final String subtitle;
  final List<String> artworkUrls;
  final Track? track;
  final PlaylistSummary? playlist;
}

class _JumpBackCard extends StatelessWidget {
  const _JumpBackCard({required this.item, required this.onTap});

  final _JumpBackItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String? singleCover = item.artworkUrls.isNotEmpty
        ? item.artworkUrls.first
        : null;
    return SizedBox(
      width: 156,
      child: AuroraSpringPressable(
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.38),
                      blurRadius: 10,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Stack(
                  children: <Widget>[
                    item.artworkUrls.length >= 4
                        ? _MiniCollageThumb(urls: item.artworkUrls)
                        : OnlineTrackArtwork(
                            artworkUrl: singleCover,
                            size: 156,
                            borderRadius: 16,
                            cacheSize: 312,
                            fallbackChild: Container(
                              width: 156,
                              height: 156,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: <Color>[
                                    Theme.of(context).colorScheme.surface,
                                    Theme.of(context).scaffoldBackgroundColor,
                                  ],
                                ),
                              ),
                              child: Icon(
                                item.playlist != null
                                    ? FluteIcons.playlist
                                    : FluteIcons.musicNote,
                                size: 42,
                                color: AuroraColors.coolGrey,
                              ),
                            ),
                          ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.black.withValues(alpha: 0.56),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.28),
                            width: 0.8,
                          ),
                        ),
                        child: const Icon(
                          FluteIcons.play,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AuroraColors.studioWhite,
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                item.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AuroraColors.coolGrey,
                  fontSize: 12,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniCollageThumb extends StatelessWidget {
  const _MiniCollageThumb({required this.urls});

  final List<String> urls;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 156,
      height: 156,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Column(
          children: <Widget>[
            Expanded(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: OnlineTrackArtwork(
                      artworkUrl: urls[0],
                      size: 78,
                      borderRadius: 0,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Expanded(
                    child: OnlineTrackArtwork(
                      artworkUrl: urls[1],
                      size: 78,
                      borderRadius: 0,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 1),
            Expanded(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: OnlineTrackArtwork(
                      artworkUrl: urls[2],
                      size: 78,
                      borderRadius: 0,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Expanded(
                    child: OnlineTrackArtwork(
                      artworkUrl: urls[3],
                      size: 78,
                      borderRadius: 0,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
