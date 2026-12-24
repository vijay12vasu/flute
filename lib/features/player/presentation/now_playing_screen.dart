import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/flute_audio_handler.dart';
import '../../../audio/audio_player_adapter.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../audio/queue_manager.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../onboarding/presentation/auth_session_provider.dart';
import '../../playlists/presentation/playlist_detail_screen.dart';
import '../../playlists/presentation/playlist_providers.dart';
import '../../search/presentation/artist_album_screen.dart';
import '../../search/presentation/search_providers.dart';
import 'lyrics_panel.dart';
import 'car_mode_screen.dart';
import 'nightstand_mode_screen.dart';
import 'up_next_queue_sheet.dart';

/// Watches playlist IDs containing the active track so the `+` / `✓`
/// Add-to-Collection icon reacts live as soon as the user updates a playlist.
final _trackPlaylistIdsProvider = StreamProvider.autoDispose
    .family<Set<int>, ({int? trackId, String? remoteFileId})>((
      Ref ref,
      ({int? trackId, String? remoteFileId}) key,
    ) {
      return ref
          .watch(playlistRepositoryProvider)
          .watchPlaylistIdsForTrack(
            trackId: key.trackId,
            remoteFileId: key.remoteFileId,
          );
    });

/// Fetches More from This Artist or Album Tracklist for the scrollable
/// below-the-fold Now Playing discovery section.
final _belowFoldCatalogProvider = FutureProvider.autoDispose
    .family<List<OnlineTrackResult>, ({String query, String excludeTitle})>((
      Ref ref,
      ({String query, String excludeTitle}) key,
    ) async {
      if (key.query.trim().length < 2) {
        return const <OnlineTrackResult>[];
      }
      try {
        final OnlineSearchPage page = await ref
            .read(onlineMusicProvider)
            .searchSongs(key.query, limit: 10);
        final String excluded = key.excludeTitle.trim().toLowerCase();
        return page.items
            .where(
              (OnlineTrackResult item) =>
                  item.title.trim().toLowerCase() != excluded,
            )
            .take(8)
            .toList(growable: false);
      } catch (_) {
        return const <OnlineTrackResult>[];
      }
    });

/// Full-screen Now Playing screen with blurred artwork backdrop, scrub bar,
/// transport controls, lyrics peek, and below-the-fold discovery rows.
class NowPlayingScreen extends ConsumerStatefulWidget {
  /// Creates a [NowPlayingScreen].
  const NowPlayingScreen({super.key});

  static final RegExp _artistSplitPattern = RegExp(
    r'\s*(?:,|&|;|\bfeat\.?|\bft\.?|\bfeaturing\b)\s*',
    caseSensitive: false,
  );
  static final RegExp _topicSuffixPattern = RegExp(
    r'\s*[-–—]\s*topic$',
    caseSensitive: false,
  );
  static const Set<String> _placeholderArtists = <String>{
    'unknown',
    'unknown artist',
    'various artists',
    'n/a',
    'none',
    '-',
    '—',
  };

  /// Splits raw track artist credits into individual, valid artist names,
  /// filtering placeholders such as `Unknown Artist` and stripping `- Topic`.
  static List<String> parseArtists(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const <String>[];
    }
    final List<String> parsed = <String>[];
    final Set<String> seen = <String>{};
    for (final String segment in raw.split(_artistSplitPattern)) {
      final String cleaned = segment
          .replaceFirst(_topicSuffixPattern, '')
          .trim();
      if (cleaned.isEmpty) {
        continue;
      }
      final String lower = cleaned.toLowerCase();
      if (_placeholderArtists.contains(lower) || !seen.add(lower)) {
        continue;
      }
      parsed.add(cleaned);
    }
    return parsed;
  }

  @override
  ConsumerState<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends ConsumerState<NowPlayingScreen> {
  final ValueNotifier<double?> _scrubPositionMs = ValueNotifier<double?>(null);
  double? _lastRawSliderValue;
  final ValueNotifier<double> _scrubPrecision = ValueNotifier<double>(1.0);
  double? _scrubStartGlobalDy;
  bool _showRemainingTime = false;
  double _dismissDragOffset = 0;
  double _coverSwipeOffset = 0;
  double _skipNudgeOffset = 0;
  bool _showHeartBurst = false;
  int? _optimisticFavoriteTrackId;
  bool? _optimisticFavorite;
  Timer? _heartBurstTimer;
  Timer? _skipNudgeTimer;

  @override
  void dispose() {
    _heartBurstTimer?.cancel();
    _skipNudgeTimer?.cancel();
    _scrubPositionMs.dispose();
    _scrubPrecision.dispose();
    super.dispose();
  }

  void _triggerSkipNudge(double deltaX) {
    _skipNudgeTimer?.cancel();
    setState(() => _skipNudgeOffset = deltaX);
    _skipNudgeTimer = Timer(const Duration(milliseconds: 160), () {
      if (mounted) {
        setState(() => _skipNudgeOffset = 0);
      }
    });
  }

  CloudAccount _targetAccount(CloudAccount? active, PlayableTrack track) =>
      active ??
      CloudAccount(
        id: 0,
        cloudType: track.cloudType,
        accountEmail: 'guest@local',
        displayName: 'Guest',
        isActive: true,
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      );

  Future<void> _openArtistScreen(
    BuildContext context, {
    required String artistName,
    required PlayableTrack track,
    required CloudAccount? activeAccount,
  }) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistAlbumScreen(
          account: _targetAccount(activeAccount, track),
          title: artistName,
          isAlbum: false,
          heroArtworkUrl: track.artworkUrl,
        ),
      ),
    );
  }

  Future<void> _onArtistSubtitleTap(
    BuildContext context, {
    required List<String> artists,
    required PlayableTrack track,
    required CloudAccount? activeAccount,
  }) async {
    if (artists.isEmpty) {
      return;
    }
    if (artists.length == 1) {
      await _openArtistScreen(
        context,
        artistName: artists.first,
        track: track,
        activeAccount: activeAccount,
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.55,
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 8, 20, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Artists',
                        style: TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w700,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  ...artists.map((String artist) {
                    return ListTile(
                      leading: const Icon(
                        Icons.person_rounded,
                        color: AuroraColors.coolGrey,
                      ),
                      title: Text(
                        artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.chevron_right_rounded,
                        color: AuroraColors.mutedSlate,
                      ),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        Navigator.of(sheetContext).pop();
                        _openArtistScreen(
                          context,
                          artistName: artist,
                          track: track,
                          activeAccount: activeAccount,
                        );
                      },
                    );
                  }),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<Track?> _ensureSavedTrackRecord({
    required PlayableTrack track,
    required Track? liveTrack,
    required CloudAccount? activeAccount,
  }) async {
    if (liveTrack != null) {
      return liveTrack;
    }
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    if (track.trackId > 0) {
      return libraryRepo.getTrackById(track.trackId);
    }
    if (activeAccount != null &&
        track.sourceType == TrackSourceTypes.online &&
        track.sourceUrl != null) {
      final String rawRemote = track.remoteFileId;
      final List<String> parts = rawRemote.split(':');
      final String providerId = parts.length >= 2
          ? parts[1]
          : track.effectiveSourceProvider;
      final String remoteId = parts.length >= 3
          ? parts.sublist(2).join(':')
          : rawRemote;
      return libraryRepo.addOnlineTrack(
        cloudAccountId: activeAccount.id,
        cloudType: activeAccount.cloudType,
        track: OnlineTrackResult(
          providerId: providerId,
          remoteId: remoteId,
          title: track.title,
          encryptedMediaUrl: track.sourceUrl!,
          durationMs: track.durationMs,
          artist: track.artist,
          album: track.album,
          artworkUrl: track.artworkUrl,
        ),
        inLibrary: false,
      );
    }
    return null;
  }

  Future<void> _toggleFavoriteTrack({
    required PlayableTrack? track,
    required Track? liveTrack,
    required CloudAccount? activeAccount,
  }) async {
    if (track == null) {
      return;
    }
    HapticFeedback.lightImpact();
    final bool previous = liveTrack?.isFavorite ?? false;
    if (mounted) {
      setState(() {
        _optimisticFavoriteTrackId = track.trackId;
        _optimisticFavorite = !previous;
      });
    }
    try {
      final Track? target = await _ensureSavedTrackRecord(
        track: track,
        liveTrack: liveTrack,
        activeAccount: activeAccount,
      );
      if (target == null) throw StateError('Track could not be saved locally');
      final bool saved = await ref
          .read(libraryRepositoryProvider)
          .toggleFavorite(target.id);
      if (mounted) {
        setState(() {
          _optimisticFavoriteTrackId = track.trackId;
          _optimisticFavorite = saved;
        });
      }
      await triggerPlaylistBackupBestEffort(ref, track.cloudType);
    } catch (_) {
      if (mounted) {
        setState(() {
          _optimisticFavoriteTrackId = track.trackId;
          _optimisticFavorite = previous;
        });
      }
    }
  }

  void _triggerHeartBurst({
    required PlayableTrack? track,
    required Track? liveTrack,
    required CloudAccount? activeAccount,
  }) {
    setState(() => _showHeartBurst = true);
    _heartBurstTimer?.cancel();
    _heartBurstTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() => _showHeartBurst = false);
      }
    });
    unawaited(
      _toggleFavoriteTrack(
        track: track,
        liveTrack: liveTrack,
        activeAccount: activeAccount,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final snapshot = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          currentTrack: s.currentTrack,
          queueLength: s.queue.length,
          processingState: s.processingState,
          isPlaying: s.isPlaying,
          duration: s.duration,
          shuffleEnabled: s.shuffleEnabled,
          repeatMode: s.repeatMode,
          playbackSpeed: s.playbackSpeed,
          hasSleepTimer: s.hasSleepTimer,
          sleepTimerRemaining: s.sleepTimerRemaining,
          sleepTimerEndOfTrack: s.sleepTimerEndOfTrack,
          errorMessage: s.errorMessage,
          canRetryNetwork: s.canRetryNetwork,
        ),
      ),
    );
    final PlaybackController controller = ref.read(
      playbackControllerProvider.notifier,
    );
    final PlayableTrack? track = snapshot.currentTrack;
    final CloudAccount? activeAccount = ref.watch(authSessionProvider).value;
    final Track? directTrack = track == null || track.trackId <= 0
        ? null
        : ref.watch(trackByIdProvider(track.trackId)).value;
    final List<Track> accountTracks = activeAccount == null
        ? const <Track>[]
        : (ref.watch(allAccountTracksProvider(activeAccount.id)).value ??
              const <Track>[]);

    Track? liveTrack = directTrack;
    if (liveTrack == null && track != null) {
      for (final Track item in accountTracks) {
        if (item.remoteFileId == track.remoteFileId) {
          liveTrack = item;
          break;
        }
      }
    }

    final bool isFavorite = _optimisticFavoriteTrackId == track?.trackId
        ? (_optimisticFavorite ?? liveTrack?.isFavorite ?? false)
        : (liveTrack?.isFavorite ?? false);
    final Set<int> playlistIds = track == null
        ? const <int>{}
        : (ref
                  .watch(
                    _trackPlaylistIdsProvider((
                      trackId: liveTrack?.id ?? track.trackId,
                      remoteFileId: track.remoteFileId,
                    )),
                  )
                  .value ??
              const <int>{});
    final bool isSavedInCollection = isFavorite || playlistIds.isNotEmpty;

    final Color? albumAccent = ref
        .watch(artworkAccentColorProvider(track?.artworkUrl))
        .value;
    final bool isBrightCover =
        ref.watch(artworkIsBrightProvider(track?.artworkUrl)).value ?? false;
    final Color glowPrimary = albumAccent ?? AuroraColors.electricCoralRose;
    final Color canvasColor = Theme.of(context).scaffoldBackgroundColor;

    final double totalMs =
        (snapshot.duration?.inMilliseconds ?? track?.durationMs ?? 0)
            .toDouble();
    final bool isBusy =
        snapshot.processingState == FluteProcessingState.loading ||
        snapshot.processingState == FluteProcessingState.buffering;

    final List<String> parsedArtists = NowPlayingScreen.parseArtists(
      track?.artist,
    );
    final String? primaryArtist = parsedArtists.isNotEmpty
        ? parsedArtists.first
        : null;
    final String? albumName = track?.album?.trim();
    final PlaybackContextInfo activeContext = ref.watch(
      playbackContextProvider,
    );
    final String contextHeaderText = activeContext.label?.isNotEmpty == true
        ? activeContext.label!.toUpperCase()
        : ((albumName != null && albumName.isNotEmpty)
              ? albumName.toUpperCase()
              : 'NOW PLAYING');

    final double dragProgress = (_dismissDragOffset / 180.0).clamp(0.0, 1.0);
    final double topCornerRadius = 28.0 * dragProgress;
    final double sheetScale = 1.0 - (0.06 * dragProgress);
    final bool isPureBlack = canvasColor == AuroraColors.pitchBlack;
    final Color primaryWash = albumAccent ?? const Color(0xFF1C1C24);
    final Color secondaryWash = albumAccent != null
        ? Color.lerp(albumAccent, const Color(0xFF181820), 0.45)!
        : const Color(0xFF141419);

    return Scaffold(
      backgroundColor: _dismissDragOffset > 0
          ? Colors.black.withValues(alpha: 0.56 * (1.0 - dragProgress * 0.65))
          : Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragUpdate: (DragUpdateDetails details) {
          if (details.delta.dy > 0 || _dismissDragOffset > 0) {
            setState(() {
              _dismissDragOffset = (_dismissDragOffset + details.delta.dy)
                  .clamp(0.0, 220.0);
            });
          }
        },
        onVerticalDragEnd: (DragEndDetails details) {
          final double dismissThreshold =
              (MediaQuery.sizeOf(context).height * 0.25).clamp(85.0, 180.0);
          if ((details.primaryVelocity ?? 0) > 400 ||
              _dismissDragOffset > dismissThreshold) {
            Navigator.of(context).pop();
          } else if (_dismissDragOffset > 0) {
            setState(() => _dismissDragOffset = 0);
          }
        },
        child: AnimatedContainer(
          duration: _dismissDragOffset == 0
              ? const Duration(milliseconds: 180)
              : Duration.zero,
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _dismissDragOffset, 0),
          child: Transform.scale(
            scale: sheetScale,
            alignment: Alignment.topCenter,
            child: ClipRRect(
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(topCornerRadius),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ColoredBox(color: canvasColor),
                  if (!isPureBlack &&
                      (track?.artworkUrl?.trim().isNotEmpty ?? false))
                    Positioned.fill(
                      child: Opacity(
                        opacity: 0.34,
                        child: RepaintBoundary(
                          child: ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: 14,
                              sigmaY: 14,
                            ),
                            child: OnlineTrackArtwork(
                              artworkUrl: track!.artworkUrl,
                              size: 640,
                              borderRadius: 0,
                              cacheSize: 48,
                              fallbackChild: const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (!isPureBlack)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 450),
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(-0.32, -0.52),
                          radius: 1.35,
                          colors: <Color>[
                            primaryWash.withValues(
                              alpha: albumAccent != null ? 0.38 : 0.45,
                            ),
                            secondaryWash.withValues(alpha: 0.24),
                            canvasColor.withValues(alpha: 0.0),
                          ],
                          stops: const <double>[0.0, 0.48, 0.92],
                        ),
                      ),
                    ),
                  if (!isPureBlack)
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 450),
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Color.lerp(
                              canvasColor,
                              primaryWash,
                              0.28,
                            )!.withValues(alpha: 0.65),
                            canvasColor.withValues(alpha: 0.45),
                            canvasColor.withValues(alpha: 0.97),
                          ],
                          stops: const <double>[0.0, 0.45, 0.90],
                        ),
                      ),
                    ),
                  if (isBrightCover)
                    const AuroraContrastGuardOverlay(isBrightCover: true),
                  SafeArea(
                    child: LayoutBuilder(
                      builder: (BuildContext context, BoxConstraints constraints) {
                        final double artworkSize =
                            (constraints.maxHeight * 0.34).clamp(156.0, 290.0);

                        return SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 6, 20, 32),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              // Top Bar: Collapse Chevron, Context + Output Pill, Queue Icon, ••• Menu
                              Row(
                                children: <Widget>[
                                  AuroraIconCapsule(
                                    tooltip: 'Close',
                                    icon: FluteIcons.chevronDown,
                                    size: 40,
                                    iconSize: 26,
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                  ),
                                  Expanded(
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: () {
                                        if (activeContext.playlistId != null &&
                                            activeAccount != null) {
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) =>
                                                  PlaylistDetailScreen(
                                                    playlistId: activeContext
                                                        .playlistId!,
                                                    account: activeAccount,
                                                  ),
                                            ),
                                          );
                                        } else if (primaryArtist != null &&
                                            primaryArtist.isNotEmpty &&
                                            track != null) {
                                          _openArtistScreen(
                                            context,
                                            artistName: primaryArtist,
                                            track: track,
                                            activeAccount: activeAccount,
                                          );
                                        }
                                      },
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          Text(
                                            contextHeaderText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              color: AuroraColors.mutedSlate,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              letterSpacing: 1.2,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.white.withValues(
                                                alpha: 0.07,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: <Widget>[
                                                Icon(
                                                  FluteIcons.speaker,
                                                  size: 11,
                                                  color: AuroraColors.coolGrey,
                                                ),
                                                SizedBox(width: 4),
                                                Text(
                                                  'Audio Output',
                                                  style: TextStyle(
                                                    color:
                                                        AuroraColors.crispLight,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Up Next',
                                    icon: const Icon(
                                      FluteIcons.playlist,
                                      color: AuroraColors.crispLight,
                                    ),
                                    onPressed: () => _openQueueSheet(context),
                                  ),
                                  IconButton(
                                    tooltip: 'More options',
                                    icon: const Icon(
                                      FluteIcons.more,
                                      color: AuroraColors.crispLight,
                                    ),
                                    onPressed: track != null
                                        ? () => _openOverflowMenuSheet(
                                            context,
                                            controller: controller,
                                            track: track,
                                            snapshot: snapshot,
                                          )
                                        : null,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),

                              // Rounded 16px Artwork with Pause Breathing Scale (-4% & dim)
                              Center(
                                child: GestureDetector(
                                  dragStartBehavior: DragStartBehavior.down,
                                  onHorizontalDragStart: (_) =>
                                      setState(() => _coverSwipeOffset = 0),
                                  onHorizontalDragUpdate:
                                      (DragUpdateDetails d) {
                                        setState(() {
                                          _coverSwipeOffset =
                                              (_coverSwipeOffset +
                                                      d.delta.dx * 0.35)
                                                  .clamp(-24, 24);
                                        });
                                      },
                                  onDoubleTap: () => _triggerHeartBurst(
                                    track: track,
                                    liveTrack: liveTrack,
                                    activeAccount: activeAccount,
                                  ),
                                  onHorizontalDragEnd:
                                      (DragEndDetails details) {
                                        final double v =
                                            details.primaryVelocity ?? 0;
                                        setState(() => _coverSwipeOffset = 0);
                                        if (v < -220) {
                                          HapticFeedback.lightImpact();
                                          controller.skipToNext();
                                        } else if (v > 220) {
                                          HapticFeedback.lightImpact();
                                          controller.skipToPrevious();
                                        }
                                      },
                                  onHorizontalDragCancel: () =>
                                      setState(() => _coverSwipeOffset = 0),
                                  child: AnimatedSlide(
                                    offset: Offset(_coverSwipeOffset / 240, 0),
                                    duration: _coverSwipeOffset == 0
                                        ? const Duration(milliseconds: 180)
                                        : Duration.zero,
                                    curve: Curves.easeOutCubic,
                                    child: AnimatedScale(
                                      scale: snapshot.isPlaying ? 1.0 : 0.94,
                                      duration: const Duration(
                                        milliseconds: 200,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: AnimatedOpacity(
                                        opacity: snapshot.isPlaying
                                            ? 1.0
                                            : 0.84,
                                        duration: const Duration(
                                          milliseconds: 200,
                                        ),
                                        child: Stack(
                                          alignment: Alignment.center,
                                          children: <Widget>[
                                            Hero(
                                              tag: 'flute_active_artwork',
                                              child: Container(
                                                width: artworkSize,
                                                height: artworkSize,
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  color:
                                                      theme.colorScheme.surface,
                                                  boxShadow: <BoxShadow>[
                                                    BoxShadow(
                                                      color: Colors.black
                                                          .withValues(
                                                            alpha: 0.48,
                                                          ),
                                                      blurRadius: 24,
                                                      offset: const Offset(
                                                        0,
                                                        12,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                child: AnimatedSwitcher(
                                                  duration: const Duration(
                                                    milliseconds: 260,
                                                  ),
                                                  switchInCurve:
                                                      Curves.easeOutCubic,
                                                  switchOutCurve:
                                                      Curves.easeOutCubic,
                                                  transitionBuilder:
                                                      (
                                                        Widget child,
                                                        Animation<double> anim,
                                                      ) => FadeTransition(
                                                        opacity: anim,
                                                        child: ScaleTransition(
                                                          scale: Tween<double>(
                                                            begin: 0.96,
                                                            end: 1.0,
                                                          ).animate(anim),
                                                          child: child,
                                                        ),
                                                      ),
                                                  child:
                                                      (track?.artworkUrl
                                                              ?.trim()
                                                              .isNotEmpty ??
                                                          false)
                                                      ? Stack(
                                                          key: ValueKey<String>(
                                                            'art-${track!.remoteFileId}-${track.artworkUrl}',
                                                          ),
                                                          fit: StackFit.expand,
                                                          children: <Widget>[
                                                            OnlineTrackArtwork(
                                                              artworkUrl: track
                                                                  .artworkUrl,
                                                              size: artworkSize,
                                                              borderRadius: 14,
                                                              cacheSize: null,
                                                              fallbackChild: Container(
                                                                decoration: BoxDecoration(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        14,
                                                                      ),
                                                                  color: theme
                                                                      .colorScheme
                                                                      .surface,
                                                                ),
                                                                child: Icon(
                                                                  Icons
                                                                      .music_note_rounded,
                                                                  size:
                                                                      artworkSize *
                                                                      0.36,
                                                                  color: Colors
                                                                      .white,
                                                                ),
                                                              ),
                                                            ),
                                                            AuroraContrastGuardOverlay(
                                                              isBrightCover:
                                                                  isBrightCover,
                                                              borderRadius: 14,
                                                            ),
                                                          ],
                                                        )
                                                      : Container(
                                                          key: ValueKey<String>(
                                                            'empty-${track?.remoteFileId ?? 'none'}',
                                                          ),
                                                          decoration: BoxDecoration(
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  14,
                                                                ),
                                                            color: theme
                                                                .colorScheme
                                                                .surface,
                                                          ),
                                                          child: Center(
                                                            child: Icon(
                                                              FluteIcons
                                                                  .musicNote,
                                                              size:
                                                                  artworkSize *
                                                                  0.36,
                                                              color:
                                                                  Colors.white,
                                                            ),
                                                          ),
                                                        ),
                                                ),
                                              ),
                                            ),
                                            if (_showHeartBurst)
                                              Icon(
                                                FluteIcons.heartFill,
                                                size: 68,
                                                color: AuroraColors
                                                    .statusEmerald
                                                    .withValues(alpha: 0.92),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 18),

                              // Song Title, Artist & '+' -> '✓' Add-to-Collection Button
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        MarqueeText(
                                          track?.title ?? 'Nothing Playing',
                                          style: Theme.of(context)
                                              .textTheme
                                              .headlineMedium
                                              ?.copyWith(
                                                fontSize: 22,
                                                fontWeight: FontWeight.w700,
                                                letterSpacing: -0.4,
                                              ),
                                        ),
                                        if (track?.artist?.trim().isNotEmpty ??
                                            false) ...<Widget>[
                                          const SizedBox(height: 2),
                                          if (parsedArtists.isEmpty)
                                            Text(
                                              track!.artist!.trim(),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white.withValues(
                                                  alpha: 0.72,
                                                ),
                                                fontSize: 15,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            )
                                          else
                                            AuroraSpringPressable(
                                              pressedScale: 0.97,
                                              child: Material(
                                                type: MaterialType.transparency,
                                                child: InkWell(
                                                  key: const ValueKey<String>(
                                                    'now_playing_artist_button',
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  onTapDown: (_) =>
                                                      HapticFeedback.selectionClick(),
                                                  onTap: () =>
                                                      _onArtistSubtitleTap(
                                                        context,
                                                        artists: parsedArtists,
                                                        track: track,
                                                        activeAccount:
                                                            activeAccount,
                                                      ),
                                                  child: ConstrainedBox(
                                                    constraints:
                                                        const BoxConstraints(
                                                          minHeight: 38,
                                                        ),
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            vertical: 6,
                                                            horizontal: 2,
                                                          ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: <Widget>[
                                                          Flexible(
                                                            child: Text(
                                                              track!.artist!
                                                                  .trim(),
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                color: Colors
                                                                    .white
                                                                    .withValues(
                                                                      alpha:
                                                                          0.80,
                                                                    ),
                                                                fontSize: 15,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w500,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 2,
                                                          ),
                                                          Icon(
                                                            Icons
                                                                .chevron_right_rounded,
                                                            size: 17,
                                                            color: Colors.white
                                                                .withValues(
                                                                  alpha: 0.62,
                                                                ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (track != null) ...<Widget>[
                                    const SizedBox(width: 8),
                                    SaveBurstRing(
                                      active: isSavedInCollection,
                                      child: IconButton(
                                        tooltip: isSavedInCollection
                                            ? 'Saved in collection'
                                            : 'Add to Liked Songs or Playlists',
                                        constraints:
                                            const BoxConstraints.tightFor(
                                              width: 42,
                                              height: 42,
                                            ),
                                        padding: EdgeInsets.zero,
                                        iconSize: 24,
                                        icon: AnimatedSwitcher(
                                          duration: const Duration(
                                            milliseconds: 220,
                                          ),
                                          switchInCurve: Curves.easeOutBack,
                                          switchOutCurve: Curves.easeOutCubic,
                                          transitionBuilder:
                                              (
                                                Widget child,
                                                Animation<double> anim,
                                              ) => ScaleTransition(
                                                scale: anim,
                                                child: child,
                                              ),
                                          child: isSavedInCollection
                                              ? const Icon(
                                                  FluteIcons.checkCircle,
                                                  key: ValueKey<String>(
                                                    'saved-check',
                                                  ),
                                                  color: AuroraColors
                                                      .statusEmerald,
                                                )
                                              : const Icon(
                                                  FluteIcons.add,
                                                  key: ValueKey<String>(
                                                    'unsaved-plus',
                                                  ),
                                                  color:
                                                      AuroraColors.studioWhite,
                                                ),
                                        ),
                                        onPressed: () => _openCollectionSheet(
                                          context,
                                          track: track,
                                          liveTrack: liveTrack,
                                          activeAccount: activeAccount,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),

                              if (snapshot.errorMessage != null) ...<Widget>[
                                const SizedBox(height: 8),
                                Text(
                                  snapshot.errorMessage!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.errorCoral,
                                    fontSize: 12,
                                  ),
                                ),
                                if (snapshot.canRetryNetwork) ...<Widget>[
                                  const SizedBox(height: 6),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Consumer(
                                      builder:
                                          (
                                            BuildContext context,
                                            WidgetRef ref,
                                            _,
                                          ) {
                                            final Duration retryPos = ref.watch(
                                              playbackControllerProvider.select(
                                                (s) => s.position,
                                              ),
                                            );
                                            return AuroraGlassPill(
                                              icon: FluteIcons.refresh,
                                              label:
                                                  'Retry from ${formatTrackDuration(retryPos)}',
                                              accentColor:
                                                  AuroraColors.studioWhite,
                                              onTap: controller.retryPlayback,
                                            );
                                          },
                                    ),
                                  ),
                                ],
                              ],
                              const SizedBox(height: 12),

                              // Playhead-Less Thickening Scrubber (Zero-Lag Seek on onChangeEnd)
                              _NowPlayingScrubberLeaf(
                                totalMs: totalMs,
                                glowPrimary: glowPrimary,
                                scrubPositionMs: _scrubPositionMs,
                                scrubPrecision: _scrubPrecision,
                                showRemainingTime: _showRemainingTime,
                                hasSleepTimer: snapshot.hasSleepTimer,
                                sleepTimerEndOfTrack:
                                    snapshot.sleepTimerEndOfTrack,
                                sleepTimerRemaining:
                                    snapshot.sleepTimerRemaining,
                                onPointerDownDy: (double dy) {
                                  _scrubStartGlobalDy = dy;
                                  _scrubPrecision.value = 1.0;
                                },
                                onPointerMoveDy: (double dy) {
                                  final double? startDy = _scrubStartGlobalDy;
                                  if (startDy == null) {
                                    return;
                                  }
                                  final double delta = (dy - startDy).abs();
                                  final double nextScale = delta > 90
                                      ? 0.25
                                      : (delta > 45 ? 0.5 : 1.0);
                                  if (nextScale != _scrubPrecision.value) {
                                    _scrubPrecision.value = nextScale;
                                  }
                                },
                                onPointerUp: () {
                                  _scrubStartGlobalDy = null;
                                  _lastRawSliderValue = null;
                                  _scrubPrecision.value = 1.0;
                                },
                                onScrubChanged:
                                    (double value, double fallbackMs) {
                                      final double base =
                                          _scrubPositionMs.value ?? fallbackMs;
                                      final double precision =
                                          _scrubPrecision.value;
                                      final double delta =
                                          _lastRawSliderValue != null
                                          ? (value - _lastRawSliderValue!) *
                                                precision
                                          : 0.0;
                                      _lastRawSliderValue = value;
                                      final double nextVal = precision < 1.0
                                          ? (base + delta).clamp(0.0, totalMs)
                                          : value;
                                      _scrubPositionMs.value = nextVal;
                                    },
                                onScrubEnd: (double value) {
                                  final double commitMs =
                                      (_scrubPositionMs.value ?? value).clamp(
                                        0.0,
                                        totalMs,
                                      );
                                  HapticFeedback.selectionClick();
                                  _scrubStartGlobalDy = null;
                                  _lastRawSliderValue = null;
                                  _scrubPrecision.value = 1.0;
                                  _scrubPositionMs.value = null;
                                  controller.seek(
                                    Duration(milliseconds: commitMs.round()),
                                  );
                                },
                                onToggleRemainingTime: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _showRemainingTime = !_showRemainingTime;
                                  });
                                },
                              ),
                              const SizedBox(height: 14),

                              // Clean 5-Button Transport Row
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: <Widget>[
                                  AuroraIconCapsule(
                                    tooltip: 'Shuffle',
                                    icon: FluteIcons.shuffle,
                                    isActive: snapshot.shuffleEnabled,
                                    size: 42,
                                    iconSize: 20,
                                    onPressed: () {
                                      controller.toggleShuffle();
                                    },
                                  ),
                                  GestureDetector(
                                    onLongPress: track == null
                                        ? null
                                        : () {
                                            HapticFeedback.mediumImpact();
                                            final Duration nextPos =
                                                ref
                                                    .read(
                                                      playbackControllerProvider,
                                                    )
                                                    .position -
                                                const Duration(seconds: 10);
                                            controller.seek(
                                              nextPos < Duration.zero
                                                  ? Duration.zero
                                                  : nextPos,
                                            );
                                            showTopFloatingPill(
                                              context,
                                              message: 'Rewound 10s',
                                              icon: FluteIcons.rewind,
                                              duration: const Duration(
                                                milliseconds: 1200,
                                              ),
                                            );
                                          },
                                    child: AnimatedSlide(
                                      offset: Offset(
                                        _skipNudgeOffset < 0
                                            ? _skipNudgeOffset / 48
                                            : 0,
                                        0,
                                      ),
                                      duration: const Duration(
                                        milliseconds: 160,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: AuroraIconCapsule(
                                        tooltip: 'Previous (Long-press -10s)',
                                        icon: FluteIcons.previous,
                                        size: 48,
                                        iconSize: 30,
                                        onPressed: track != null
                                            ? () {
                                                _triggerSkipNudge(-4);
                                                controller.skipToPrevious();
                                              }
                                            : null,
                                      ),
                                    ),
                                  ),
                                  AuroraSpringPressable(
                                    pressedScale: 0.94,
                                    enabled: track != null,
                                    child: Container(
                                      width: 64,
                                      height: 64,
                                      decoration: const BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: AuroraColors.studioWhite,
                                      ),
                                      child: IconButton(
                                        tooltip: snapshot.isPlaying
                                            ? 'Pause'
                                            : 'Play',
                                        onPressed: track != null
                                            ? controller.togglePlayPause
                                            : null,
                                        icon: isBusy
                                            ? const SizedBox(
                                                width: 24,
                                                height: 24,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2.5,
                                                      color: Colors.black,
                                                    ),
                                              )
                                            : MorphingPlayPauseIcon(
                                                isPlaying: snapshot.isPlaying,
                                                size: 38,
                                                color: Colors.black,
                                              ),
                                      ),
                                    ),
                                  ),
                                  GestureDetector(
                                    onLongPress: track == null
                                        ? null
                                        : () {
                                            HapticFeedback.mediumImpact();
                                            final Duration cur = ref
                                                .read(
                                                  playbackControllerProvider,
                                                )
                                                .position;
                                            final Duration maxDur = Duration(
                                              milliseconds: totalMs > 0
                                                  ? totalMs.round()
                                                  : 999999,
                                            );
                                            final Duration target =
                                                cur +
                                                const Duration(seconds: 10);
                                            controller.seek(
                                              target > maxDur ? maxDur : target,
                                            );
                                            showTopFloatingPill(
                                              context,
                                              message: 'Skipped +10s',
                                              icon: FluteIcons.fastForward,
                                              duration: const Duration(
                                                milliseconds: 1200,
                                              ),
                                            );
                                          },
                                    child: AnimatedSlide(
                                      offset: Offset(
                                        _skipNudgeOffset > 0
                                            ? _skipNudgeOffset / 48
                                            : 0,
                                        0,
                                      ),
                                      duration: const Duration(
                                        milliseconds: 160,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: AuroraIconCapsule(
                                        tooltip: 'Next (Long-press +10s)',
                                        icon: FluteIcons.next,
                                        size: 48,
                                        iconSize: 30,
                                        onPressed: track != null
                                            ? () {
                                                _triggerSkipNudge(4);
                                                controller.skipToNext();
                                              }
                                            : null,
                                      ),
                                    ),
                                  ),
                                  AuroraIconCapsule(
                                    tooltip: 'Repeat Mode',
                                    icon:
                                        snapshot.repeatMode ==
                                            FluteRepeatMode.one
                                        ? FluteIcons.repeatOnce
                                        : FluteIcons.repeat,
                                    isActive:
                                        snapshot.repeatMode !=
                                        FluteRepeatMode.off,
                                    size: 42,
                                    iconSize: 20,
                                    onPressed: () {
                                      controller.cycleRepeatMode();
                                    },
                                  ),
                                ],
                              ),

                              // Scrollable Below-the-Fold Discovery Sections
                              if (track != null) ...<Widget>[
                                const SizedBox(height: 24),
                                PeekableCinematicLyricsCard(
                                  track: track,
                                  accentColor: glowPrimary,
                                ),
                                if (primaryArtist != null &&
                                    primaryArtist.isNotEmpty) ...<Widget>[
                                  const SizedBox(height: 22),
                                  _BelowFoldDiscoverySection(
                                    heading: 'MORE FROM $primaryArtist'
                                        .toUpperCase(),
                                    query: primaryArtist,
                                    excludeTitle: track.title,
                                    cloudType:
                                        activeAccount?.cloudType ??
                                        track.cloudType,
                                  ),
                                ],
                                if (albumName != null &&
                                    albumName.isNotEmpty) ...<Widget>[
                                  const SizedBox(height: 22),
                                  _BelowFoldDiscoverySection(
                                    heading: 'FROM $albumName'.toUpperCase(),
                                    query:
                                        primaryArtist != null &&
                                            primaryArtist.isNotEmpty
                                        ? '$albumName $primaryArtist'
                                        : albumName,
                                    excludeTitle: track.title,
                                    cloudType:
                                        activeAccount?.cloudType ??
                                        track.cloudType,
                                  ),
                                ],
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Multi-select sheet for Liked Songs + Playlists opened by the `+` / `✓`
  /// button right beside Song Title & Artist.
  Future<void> _openCollectionSheet(
    BuildContext context, {
    required PlayableTrack track,
    required Track? liveTrack,
    required CloudAccount? activeAccount,
  }) async {
    HapticFeedback.selectionClick();
    final Track? target = await _ensureSavedTrackRecord(
      track: track,
      liveTrack: liveTrack,
      activeAccount: activeAccount,
    );
    if (target == null || !context.mounted) {
      return;
    }

    final PlaylistRepository playlistRepo = ref.read(
      playlistRepositoryProvider,
    );
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    final Set<int> initialPlaylistIds = await playlistRepo
        .getPlaylistIdsForTrack(
          trackId: target.id,
          remoteFileId: track.remoteFileId,
        );
    final List<PlaylistSummary> allPlaylists = await playlistRepo
        .getPlaylists();

    if (!context.mounted) {
      return;
    }

    bool likedChecked = target.isFavorite;
    final Set<int> checkedPlaylistIds = Set<int>.from(initialPlaylistIds);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext sheetContext, StateSetter setSheetState) {
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.72,
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
                      child: Row(
                        children: <Widget>[
                          const Expanded(
                            child: Text(
                              'Save to Collection',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            icon: const Icon(FluteIcons.add, size: 18),
                            label: const Text('New Playlist'),
                            onPressed: () async {
                              final String? createdName =
                                  await showPlaylistNameDialog(
                                    sheetContext,
                                    title: 'New Playlist',
                                    confirmLabel: 'Create',
                                  );
                              if (createdName == null) {
                                return;
                              }
                              final Playlist created = await playlistRepo
                                  .createPlaylist(name: createdName);
                              await playlistRepo.addTrackToPlaylist(
                                playlistId: created.id,
                                trackId: target.id,
                              );
                              await triggerPlaylistBackupBestEffort(
                                ref,
                                track.cloudType,
                              );
                              allPlaylists.insert(
                                0,
                                PlaylistSummary(
                                  playlist: created,
                                  trackCount: 1,
                                  previewTracks: <Track>[target],
                                ),
                              );
                              setSheetState(() {
                                checkedPlaylistIds.add(created.id);
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        children: <Widget>[
                          CheckboxListTile(
                            value: likedChecked,
                            activeColor: AuroraColors.statusEmerald,
                            checkColor: Colors.black,
                            secondary: const Icon(
                              FluteIcons.heartFill,
                              color: AuroraColors.statusEmerald,
                            ),
                            title: const Text(
                              'Liked Songs',
                              style: TextStyle(
                                color: AuroraColors.crispLight,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onChanged: (_) async {
                              final bool next = await libraryRepo
                                  .toggleFavorite(target.id);
                              await triggerPlaylistBackupBestEffort(
                                ref,
                                track.cloudType,
                              );
                              setSheetState(() {
                                likedChecked = next;
                              });
                            },
                          ),
                          for (final PlaylistSummary summary in allPlaylists)
                            CheckboxListTile(
                              value: checkedPlaylistIds.contains(
                                summary.playlist.id,
                              ),
                              activeColor: AuroraColors.statusEmerald,
                              checkColor: Colors.black,
                              secondary: const Icon(
                                FluteIcons.playlist,
                                color: AuroraColors.coolGrey,
                              ),
                              title: Text(
                                summary.playlist.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.crispLight,
                                ),
                              ),
                              onChanged: (bool? checked) async {
                                final bool shouldCheck = checked == true;
                                final bool wasChecked = checkedPlaylistIds
                                    .contains(summary.playlist.id);
                                setSheetState(() {
                                  if (shouldCheck) {
                                    checkedPlaylistIds.add(summary.playlist.id);
                                  } else {
                                    checkedPlaylistIds.remove(
                                      summary.playlist.id,
                                    );
                                  }
                                });
                                HapticFeedback.selectionClick();
                                try {
                                  if (shouldCheck) {
                                    await playlistRepo.addTrackToPlaylist(
                                      playlistId: summary.playlist.id,
                                      trackId: target.id,
                                    );
                                  } else {
                                    await playlistRepo.removeTrackFromPlaylist(
                                      playlistId: summary.playlist.id,
                                      trackId: target.id,
                                    );
                                  }
                                  await triggerPlaylistBackupBestEffort(
                                    ref,
                                    track.cloudType,
                                  );
                                } catch (_) {
                                  if (sheetContext.mounted) {
                                    setSheetState(() {
                                      if (wasChecked) {
                                        checkedPlaylistIds.add(
                                          summary.playlist.id,
                                        );
                                      } else {
                                        checkedPlaylistIds.remove(
                                          summary.playlist.id,
                                        );
                                      }
                                    });
                                  }
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
                      child: AuroraAccentButton(
                        label: 'Done',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Clean `•••` sheet containing Start Song Radio, Sleep Timer, Playback
  /// Speed, Song Info card, and Share.
  Future<void> _openOverflowMenuSheet(
    BuildContext context, {
    required PlaybackController controller,
    required PlayableTrack track,
    required ({
      PlayableTrack? currentTrack,
      int queueLength,
      FluteProcessingState processingState,
      bool isPlaying,
      Duration? duration,
      bool shuffleEnabled,
      FluteRepeatMode repeatMode,
      double playbackSpeed,
      bool hasSleepTimer,
      Duration? sleepTimerRemaining,
      bool sleepTimerEndOfTrack,
      String? errorMessage,
      bool canRetryNetwork,
    })
    snapshot,
  }) async {
    final AudioQualityMode quality = ref.read(audioQualityModeProvider);
    final String speedLabel = '${_formatSpeed(snapshot.playbackSpeed)}x';
    final String sleepLabel = snapshot.sleepTimerEndOfTrack
        ? 'Finish current song'
        : (snapshot.sleepTimerRemaining != null
              ? formatTrackDuration(snapshot.sleepTimerRemaining)
              : 'Off');

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  // Song Info Header Card
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
                    child: Row(
                      children: <Widget>[
                        OnlineTrackArtwork(
                          artworkUrl: track.artworkUrl,
                          size: 56,
                          borderRadius: 12,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.crispLight,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                <String>[
                                  if (track.artist?.trim().isNotEmpty == true)
                                    track.artist!.trim(),
                                  if (track.album?.trim().isNotEmpty == true)
                                    track.album!.trim(),
                                ].join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.mutedSlate,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${formatTrackDuration(snapshot.duration ?? track.duration)} • ${quality.label}',
                                style: const TextStyle(
                                  color: AuroraColors.coolGrey,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: tabularNumericFeatures,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.device,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Car / Commute Mode',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const CarModeScreen(),
                        ),
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.radio,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Start Song Radio',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    subtitle: const Text(
                      'Auto-queue official studio tracks in this vibe',
                      style: TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _startSongRadio(context, controller, track);
                    },
                  ),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.moon,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Sleep Timer',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    trailing: Text(
                      sleepLabel,
                      style: const TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                        fontFeatures: tabularNumericFeatures,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _openSleepTimerSheet(context, controller);
                    },
                  ),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.speed,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Playback Speed',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    trailing: Text(
                      speedLabel,
                      style: const TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                        fontFeatures: tabularNumericFeatures,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _openSpeedSheet(
                        context,
                        controller,
                        snapshot.playbackSpeed,
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.lyrics,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Full-Screen Lyrics',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      openFullScreenCinematicLyrics(context, track: track);
                    },
                  ),
                  ListTile(
                    leading: const Icon(
                      FluteIcons.moon,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Nightstand Vinyl & Clock',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const NightstandModeScreen(),
                        ),
                      );
                    },
                  ),
                  if (track.trackId > 0) ...<Widget>[
                    ListTile(
                      leading: const Icon(
                        FluteIcons.snooze,
                        color: AuroraColors.mutedSlate,
                      ),
                      title: const Text(
                        'Snooze Song for 30 Days',
                        style: TextStyle(color: AuroraColors.crispLight),
                      ),
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await ref
                            .read(libraryRepositoryProvider)
                            .snoozeTrack(track.trackId);
                        await controller.skipToNext();
                        if (context.mounted) {
                          showTopFloatingPill(
                            context,
                            message: '"${track.title}" snoozed for 30 days',
                            icon: FluteIcons.snooze,
                          );
                        }
                      },
                    ),
                    ListTile(
                      leading: Icon(
                        track.excludedFromTaste
                            ? FluteIcons.eye
                            : FluteIcons.eyeSlash,
                        color: AuroraColors.mutedSlate,
                      ),
                      title: Text(
                        track.excludedFromTaste
                            ? 'Include in Taste Profile'
                            : 'Exclude from Taste Profile',
                        style: const TextStyle(color: AuroraColors.crispLight),
                      ),
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        final bool next = !track.excludedFromTaste;
                        await ref
                            .read(libraryRepositoryProvider)
                            .setExcludedFromTaste(track.trackId, next);
                        if (context.mounted) {
                          showTopFloatingPill(
                            context,
                            message: next
                                ? 'Excluded from Smart Shuffle & recommendations'
                                : 'Included in Taste Profile',
                            icon: FluteIcons.chart,
                          );
                        }
                      },
                    ),
                  ],
                  ListTile(
                    leading: const Icon(
                      FluteIcons.share,
                      color: AuroraColors.crispLight,
                    ),
                    title: const Text(
                      'Share Song',
                      style: TextStyle(color: AuroraColors.crispLight),
                    ),
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      final String text =
                          (track.artist?.trim().isNotEmpty ?? false)
                          ? '${track.title} — ${track.artist}'
                          : track.title;
                      await NativeDeviceFeatures.instance.shareText(
                        text: 'Listening to $text on Flute',
                        subject: track.title,
                      );
                      if (context.mounted) {
                        showTopFloatingPill(
                          context,
                          message: 'Shared "$text"',
                          icon: FluteIcons.share,
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _startSongRadio(
    BuildContext context,
    PlaybackController controller,
    PlayableTrack seed,
  ) async {
    final String artistPart = (seed.artist ?? '').split(',').first.trim();
    final String query = artistPart.isNotEmpty
        ? '$artistPart ${seed.title}'
        : seed.title;
    try {
      final OnlineSearchPage page = await ref
          .read(onlineMusicProvider)
          .searchSongs(query, limit: 15);
      final List<PlayableTrack> radio = page.items
          .map(
            (OnlineTrackResult r) =>
                onlineResultToPlayableTrack(r, cloudType: seed.cloudType),
          )
          .toList(growable: false);
      if (radio.isEmpty) {
        if (context.mounted) {
          showTopFloatingPill(
            context,
            message: 'No Song Radio tracks found right now',
            isError: true,
          );
        }
        return;
      }
      await controller.startRadioQueue(radio);
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message: 'Started Song Radio (${radio.length} tracks)',
          icon: FluteIcons.radio,
        );
      }
    } catch (error) {
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message: 'Could not start Song Radio: $error',
          isError: true,
        );
      }
    }
  }

  String _formatSpeed(double speed) {
    if (speed == speed.roundToDouble()) {
      return speed.toStringAsFixed(1);
    }
    return speed.toString();
  }

  Future<void> _openSpeedSheet(
    BuildContext context,
    PlaybackController controller,
    double currentSpeed,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final double maxSheetHeight =
            MediaQuery.sizeOf(sheetContext).height * 0.75;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 6, 20, 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Playback Speed',
                        style: TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w700,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  ...FluteAudioHandler.supportedSpeeds.map((double speed) {
                    final bool selected = (speed - currentSpeed).abs() < 0.01;
                    return ListTile(
                      selected: selected,
                      title: Text(
                        '${_formatSpeed(speed)}x',
                        style: TextStyle(
                          color: selected
                              ? AuroraColors.studioWhite
                              : AuroraColors.crispLight,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          fontFeatures: tabularNumericFeatures,
                        ),
                      ),
                      trailing: selected
                          ? const Icon(
                              FluteIcons.done,
                              color: AuroraColors.studioWhite,
                            )
                          : null,
                      onTap: () async {
                        await controller.setPlaybackSpeed(speed);
                        if (sheetContext.mounted) {
                          Navigator.of(sheetContext).pop();
                        }
                      },
                    );
                  }),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openSleepTimerSheet(
    BuildContext context,
    PlaybackController controller,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final double maxSheetHeight =
            MediaQuery.sizeOf(sheetContext).height * 0.75;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 6, 20, 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Sleep Timer (10s Smooth Fade-Out)',
                        style: TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w700,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  ...SleepTimerOption.values.map((SleepTimerOption option) {
                    return ListTile(
                      title: Text(
                        option.label,
                        style: const TextStyle(color: AuroraColors.crispLight),
                      ),
                      subtitle: option == SleepTimerOption.endOfTrack
                          ? const Text(
                              'Finish current song',
                              style: TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 12,
                              ),
                            )
                          : null,
                      onTap: () {
                        controller.setSleepTimer(option);
                        Navigator.of(sheetContext).pop();
                      },
                    );
                  }),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openQueueSheet(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const UpNextQueueSheet(),
    );
  }
}

class _BelowFoldDiscoverySection extends ConsumerWidget {
  const _BelowFoldDiscoverySection({
    required this.heading,
    required this.query,
    required this.excludeTitle,
    required this.cloudType,
  });

  final String heading;
  final String query;
  final String excludeTitle;
  final dynamic cloudType;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<OnlineTrackResult>> tracksAsync = ref.watch(
      _belowFoldCatalogProvider((query: query, excludeTitle: excludeTitle)),
    );

    return tracksAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => const SizedBox.shrink(),
      data: (List<OnlineTrackResult> items) {
        if (items.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              heading,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontSize: 11,
                letterSpacing: 1.1,
                color: AuroraColors.mutedSlate,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 152,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (BuildContext context, int idx) {
                  final OnlineTrackResult item = items[idx];
                  return SizedBox(
                    width: 114,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        final List<PlayableTrack> queue = items
                            .map(
                              (OnlineTrackResult r) =>
                                  onlineResultToPlayableTrack(
                                    r,
                                    cloudType: cloudType,
                                  ),
                            )
                            .toList(growable: false);
                        ref
                            .read(playbackControllerProvider.notifier)
                            .playTracks(queue, startIndex: idx);
                      },
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          OnlineTrackArtwork(
                            artworkUrl: item.artworkUrl,
                            size: 110,
                            borderRadius: 12,
                            cacheSize: 160,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                          if (item.artist?.trim().isNotEmpty == true)
                            Text(
                              item.artist!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AuroraColors.mutedSlate,
                                fontSize: 11,
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Isolated scrubber leaf widget so playback `position` ticks and interactive
/// scrubber drag updates never rebuild the [NowPlayingScreen] backdrop or
/// artwork.
class _NowPlayingScrubberLeaf extends ConsumerWidget {
  const _NowPlayingScrubberLeaf({
    required this.totalMs,
    required this.glowPrimary,
    required this.scrubPositionMs,
    required this.scrubPrecision,
    required this.showRemainingTime,
    required this.hasSleepTimer,
    required this.sleepTimerEndOfTrack,
    required this.sleepTimerRemaining,
    required this.onPointerDownDy,
    required this.onPointerMoveDy,
    required this.onPointerUp,
    required this.onScrubChanged,
    required this.onScrubEnd,
    required this.onToggleRemainingTime,
  });

  final double totalMs;
  final Color glowPrimary;
  final ValueNotifier<double?> scrubPositionMs;
  final ValueNotifier<double> scrubPrecision;
  final bool showRemainingTime;
  final bool hasSleepTimer;
  final bool sleepTimerEndOfTrack;
  final Duration? sleepTimerRemaining;
  final ValueChanged<double> onPointerDownDy;
  final ValueChanged<double> onPointerMoveDy;
  final VoidCallback onPointerUp;
  final void Function(double value, double fallbackMs) onScrubChanged;
  final ValueChanged<double> onScrubEnd;
  final VoidCallback onToggleRemainingTime;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((s) => s.position),
    );

    return ValueListenableBuilder<double?>(
      valueListenable: scrubPositionMs,
      builder: (BuildContext context, double? scrubMs, _) {
        final double currentMs = (scrubMs ?? position.inMilliseconds.toDouble())
            .clamp(0.0, totalMs > 0 ? totalMs : 1.0);
        final bool isScrubbing = scrubMs != null;
        final double progressFraction = totalMs > 0
            ? (currentMs / totalMs).clamp(0.0, 1.0)
            : 0.0;

        return Column(
          children: <Widget>[
            SizedBox(
              height: 28,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: <Widget>[
                  if (isScrubbing)
                    Positioned(
                      top: -34,
                      left: 6,
                      right: 6,
                      child: IgnorePointer(
                        child: Align(
                          alignment: Alignment(
                            -1.0 + 2.0 * progressFraction,
                            0.0,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF222228),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.14),
                                width: 0.75,
                              ),
                            ),
                            child: Text(
                              formatTrackDuration(
                                Duration(milliseconds: currentMs.round()),
                              ),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                fontFeatures: tabularNumericFeatures,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      height: isScrubbing ? 7.0 : 3.0,
                      width: double.infinity,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: Colors.white.withValues(alpha: 0.22),
                      ),
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: progressFraction,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (PointerDownEvent ev) =>
                        onPointerDownDy(ev.position.dy),
                    onPointerMove: (PointerMoveEvent ev) =>
                        onPointerMoveDy(ev.position.dy),
                    onPointerUp: (_) => onPointerUp(),
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: Colors.transparent,
                        inactiveTrackColor: Colors.transparent,
                        thumbShape: SliderComponentShape.noThumb,
                        overlayShape: SliderComponentShape.noOverlay,
                      ),
                      child: Slider(
                        value: totalMs > 0 ? currentMs : 0.0,
                        min: 0.0,
                        max: totalMs > 0 ? totalMs : 1.0,
                        onChanged: totalMs > 0
                            ? (double value) => onScrubChanged(value, currentMs)
                            : null,
                        onChangeEnd: totalMs > 0 ? onScrubEnd : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text(
                    formatTrackDuration(
                      Duration(milliseconds: currentMs.round()),
                    ),
                    style: const TextStyle(
                      color: AuroraColors.mutedSlate,
                      fontSize: 12,
                      fontFeatures: tabularNumericFeatures,
                    ),
                  ),
                  ValueListenableBuilder<double>(
                    valueListenable: scrubPrecision,
                    builder: (BuildContext context, double precision, _) {
                      if (isScrubbing && precision < 1.0) {
                        return Text(
                          '${precision == 0.5 ? 'Half' : 'Fine'}-speed scrub',
                          style: const TextStyle(
                            color: AuroraColors.studioWhite,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        );
                      }
                      if (hasSleepTimer) {
                        return Flexible(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              sleepTimerEndOfTrack
                                  ? 'Sleep: End of Track'
                                  : 'Sleep: ${formatTrackDuration(sleepTimerRemaining)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: AuroraColors.coolGrey,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                fontFeatures: tabularNumericFeatures,
                              ),
                            ),
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                  GestureDetector(
                    onTap: onToggleRemainingTime,
                    child: Text(
                      totalMs > 0
                          ? (showRemainingTime
                                ? '-${formatTrackDuration(Duration(milliseconds: (totalMs - currentMs).clamp(0, totalMs).round()))}'
                                : formatTrackDuration(
                                    Duration(milliseconds: totalMs.round()),
                                  ))
                          : '0:00',
                      style: const TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                        fontFeatures: tabularNumericFeatures,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
