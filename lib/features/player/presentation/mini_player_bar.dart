import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/audio_player_adapter.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../stream_links/stream_link_models.dart';
import 'now_playing_screen.dart';

/// Compact floating player docked above the navigation pill whenever a track is active.
///
/// Supports horizontal swipe-to-skip (left = Next, right = Previous), vertical
/// swipe-up / tap-to-open [NowPlayingScreen], and scoped progress updates.
class MiniPlayerBar extends ConsumerStatefulWidget {
  /// Creates a [MiniPlayerBar].
  const MiniPlayerBar({super.key, this.onOpenNowPlaying});

  /// Called immediately before opening Now Playing.
  final VoidCallback? onOpenNowPlaying;

  @override
  ConsumerState<MiniPlayerBar> createState() => _MiniPlayerBarState();
}

class _MiniPlayerBarState extends ConsumerState<MiniPlayerBar> {
  double _coverSwipeOffset = 0;

  @override
  Widget build(BuildContext context) {
    final WidgetRef ref = this.ref;
    final snapshot = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          currentTrack: s.currentTrack,
          errorMessage: s.errorMessage,
          duration: s.duration,
        ),
      ),
    );

    final PlayableTrack? track = snapshot.currentTrack;
    if (track == null) {
      return const SizedBox.shrink();
    }

    final PlaybackController controller = ref.read(
      playbackControllerProvider.notifier,
    );
    final Duration? total = snapshot.duration;
    final Color? artAccent = ref
        .watch(artworkAccentColorProvider(track.artworkUrl))
        .value;
    final Color surfaceBase = Theme.of(context).colorScheme.surface;
    final Color surfaceTint = artAccent != null
        ? Color.lerp(artAccent, surfaceBase, 0.56)!
        : surfaceBase;

    void openNowPlaying() {
      widget.onOpenNowPlaying?.call();
      Navigator.of(context).push(
        PageRouteBuilder<void>(
          opaque: false,
          transitionDuration: const Duration(milliseconds: 220),
          reverseTransitionDuration: const Duration(milliseconds: 200),
          pageBuilder: (_, _, _) => const NowPlayingScreen(),
          transitionsBuilder: (_, Animation<double> anim, _, Widget child) {
            final CurvedAnimation curved = CurvedAnimation(
              parent: anim,
              curve: Curves.easeOutCubic,
            );
            return SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.14),
                end: Offset.zero,
              ).animate(curved),
              child: FadeTransition(opacity: curved, child: child),
            );
          },
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragEnd: (DragEndDetails details) {
          final double velocity = details.primaryVelocity ?? 0;
          setState(() => _coverSwipeOffset = 0);
          if (velocity < -180) {
            HapticFeedback.selectionClick();
            unawaited(controller.skipToNext());
          } else if (velocity > 180) {
            HapticFeedback.selectionClick();
            unawaited(controller.skipToPrevious());
          }
        },
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          setState(() {
            _coverSwipeOffset = (_coverSwipeOffset + details.delta.dx * 0.45)
                .clamp(-20, 20);
          });
        },
        onHorizontalDragCancel: () => setState(() => _coverSwipeOffset = 0),
        onVerticalDragEnd: (DragEndDetails details) {
          final double velocity = details.primaryVelocity ?? 0;
          if (velocity < -180) {
            HapticFeedback.selectionClick();
            openNowPlaying();
          }
        },
        child: AuroraLiquidGlassOverlay(
          borderRadius: 14,
          sigma: 0,
          tintColor: surfaceTint,
          fillAlpha: 0.95,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: openNowPlaying,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: artAccent != null
                    ? Color.lerp(
                        Theme.of(context).scaffoldBackgroundColor ==
                                AuroraColors.studioCanvas
                            ? const Color(0xFF18181D)
                            : surfaceTint,
                        artAccent,
                        0.22,
                      )!
                    : (Theme.of(context).scaffoldBackgroundColor ==
                              AuroraColors.studioCanvas
                          ? const Color(0xFF18181D)
                          : surfaceTint),
              ),
              child: SizedBox(
                height: 60,
                child: Column(
                  mainAxisSize: MainAxisSize.max,
                  children: <Widget>[
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 5, 4, 4),
                        child: Row(
                          children: <Widget>[
                            AnimatedSlide(
                              offset: Offset(_coverSwipeOffset / 42, 0),
                              duration: _coverSwipeOffset == 0
                                  ? const Duration(milliseconds: 180)
                                  : Duration.zero,
                              curve: Curves.easeOutCubic,
                              child: Hero(
                                tag: 'flute_active_artwork',
                                child:
                                    track.sourceType ==
                                            TrackSourceTypes.online &&
                                        (track.artworkUrl?.trim().isNotEmpty ??
                                            false)
                                    ? OnlineTrackArtwork(
                                        artworkUrl: track.artworkUrl,
                                        size: 44,
                                        borderRadius: 8,
                                        fallbackChild:
                                            const _DefaultMiniArtwork(),
                                      )
                                    : const _DefaultMiniArtwork(),
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  MarqueeText(
                                    track.title,
                                    style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 1.5),
                                  if (snapshot.errorMessage != null)
                                    Text(
                                      snapshot.errorMessage!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .error,
                                        fontSize: 12,
                                      ),
                                    )
                                  else
                                    _MiniPlayerSubtitle(
                                      track: track,
                                      total: total,
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            const _MiniPlayerPlayPauseAction(),
                            IconButton(
                              tooltip: 'Next Track',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                FluteIcons.next,
                                color: Theme.of(context).colorScheme.onSurface,
                                size: 24,
                              ),
                              onPressed: () =>
                                  unawaited(controller.skipToNext()),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: SizedBox(
                        height: 2,
                        child: _MiniPlayerProgressLine(
                          total: total,
                          accentColor: AuroraColors.studioWhite,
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
    );
  }
}

class _MiniPlayerPlayPauseAction extends ConsumerWidget {
  const _MiniPlayerPlayPauseAction();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ({bool isPlaying, bool isBusy, bool canRetryNetwork}) state = ref
        .watch(
          playbackControllerProvider.select(
            (s) => (
              isPlaying: s.isPlaying,
              isBusy:
                  s.processingState == FluteProcessingState.loading ||
                  s.processingState == FluteProcessingState.buffering,
              canRetryNetwork: s.canRetryNetwork,
            ),
          ),
        );
    final PlaybackController controller = ref.read(
      playbackControllerProvider.notifier,
    );

    if (state.canRetryNetwork) {
      return AuroraIconCapsule(
        tooltip: 'Retry Playback',
        icon: Icons.refresh_rounded,
        size: 38,
        iconSize: 21,
        onPressed: controller.retryPlayback,
      );
    }
    if (state.isBusy) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 10),
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
        ),
      );
    }
    return RepaintBoundary(
      child: AuroraSpringPressable(
        pressedScale: 0.92,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => HapticFeedback.selectionClick(),
          child: AuroraIconCapsule(
            tooltip: state.isPlaying ? 'Pause' : 'Play',
            icon: FluteIcons.play,
            iconWidget: MorphingPlayPauseIcon(
              isPlaying: state.isPlaying,
              size: 23,
            ),
            size: 38,
            iconSize: 23,
            onPressed: () => unawaited(
              controller.togglePlayPause().catchError((Object _) {}),
            ),
          ),
        ),
      ),
    );
  }
}

class _DefaultMiniArtwork extends StatelessWidget {
  const _DefaultMiniArtwork();

  @override
  Widget build(BuildContext context) {
    final Color surface = Theme.of(context).colorScheme.surface;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: surface,
      ),
      child: Icon(
        Icons.music_note_rounded,
        color: Theme.of(context).colorScheme.onSurface,
        size: 21,
      ),
    );
  }
}

class _MiniPlayerSubtitle extends ConsumerWidget {
  const _MiniPlayerSubtitle({required this.track, required this.total});

  final PlayableTrack track;
  final Duration? total;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((s) => s.position),
    );

    final String timeOrSource = total != null
        ? '${formatTrackDuration(position)} / ${formatTrackDuration(total)}'
        : switch (track.sourceType) {
            TrackSourceTypes.online => 'Online Search',
            TrackSourceTypes.youtube => 'YouTube Audio',
            _ => track.cloudType.displayName,
          };
    final String? artist = track.sourceType == TrackSourceTypes.online
        ? track.artist?.trim()
        : null;
    final String text = (artist != null && artist.isNotEmpty)
        ? '$artist • $timeOrSource'
        : timeOrSource;

    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 12,
        fontFeatures: tabularNumericFeatures,
      ),
    );
  }
}

class _MiniPlayerProgressLine extends ConsumerWidget {
  const _MiniPlayerProgressLine({
    required this.total,
    required this.accentColor,
  });

  final Duration? total;
  final Color accentColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Duration position = ref.watch(
      playbackControllerProvider.select((s) => s.position),
    );
    final double progress = (total != null && total!.inMilliseconds > 0)
        ? (position.inMilliseconds / total!.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return SizedBox(
      height: 2,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ColoredBox(color: Colors.white.withValues(alpha: 0.18)),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress,
            child: ColoredBox(color: accentColor),
          ),
        ],
      ),
    );
  }
}
