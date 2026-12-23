import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/audio_player_adapter.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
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
          isPlaying: s.isPlaying,
          processingState: s.processingState,
          canRetryNetwork: s.canRetryNetwork,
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
    final bool isBusy =
        snapshot.processingState == FluteProcessingState.loading ||
        snapshot.processingState == FluteProcessingState.buffering;
    final Color? artAccent = ref
        .watch(artworkAccentColorProvider(track.artworkUrl))
        .value;
    final Color surfaceBase = Theme.of(context).colorScheme.surface;
    final Color surfaceTint = artAccent != null
        ? Color.lerp(artAccent, surfaceBase, 0.56)!
        : surfaceBase;
    final Color progressColor =
        artAccent ?? Theme.of(context).colorScheme.primary;

    void openNowPlaying() {
      widget.onOpenNowPlaying?.call();
      Navigator.of(context).push(
        PageRouteBuilder<void>(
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
          borderRadius: 16,
          sigma: 0,
          tintColor: surfaceTint,
          fillAlpha: 0.95,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: openNowPlaying,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: <Color>[
                    Color.lerp(
                      surfaceTint,
                      artAccent ?? surfaceTint,
                      0.16,
                    )!.withValues(alpha: 0.98),
                    surfaceTint.withValues(alpha: 0.97),
                    Color.lerp(
                      surfaceTint,
                      Theme.of(context).colorScheme.primary,
                      0.08,
                    )!,
                  ],
                  stops: const <double>[0, 0.58, 1],
                ),
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.09),
                  width: 0.8,
                ),
              ),
              child: SizedBox(
                height: 58,
                child: Column(
                  mainAxisSize: MainAxisSize.max,
                  children: <Widget>[
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 4, 5, 4),
                        child: Row(
                          children: <Widget>[
                            AnimatedSlide(
                              offset: Offset(_coverSwipeOffset / 42, 0),
                              duration: _coverSwipeOffset == 0
                                  ? const Duration(milliseconds: 180)
                                  : Duration.zero,
                              curve: Curves.easeOutCubic,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color:
                                          (artAccent ??
                                                  Theme.of(context)
                                                      .colorScheme
                                                      .primary)
                                              .withValues(alpha: 0.28),
                                      blurRadius: 8,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Hero(
                                  tag: 'flute_active_artwork',
                                  child:
                                      track.sourceType ==
                                              TrackSourceTypes.online &&
                                          (track.artworkUrl
                                                  ?.trim()
                                                  .isNotEmpty ??
                                              false)
                                      ? OnlineTrackArtwork(
                                          artworkUrl: track.artworkUrl,
                                          size: 42,
                                          borderRadius: 10,
                                          fallbackChild:
                                              const _DefaultMiniArtwork(),
                                        )
                                      : const _DefaultMiniArtwork(),
                                ),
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
                                      fontWeight: FontWeight.w700,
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
                            if (snapshot.canRetryNetwork)
                              AuroraIconCapsule(
                                tooltip: 'Retry Playback',
                                icon: Icons.refresh_rounded,
                                size: 38,
                                iconSize: 21,
                                onPressed: controller.retryPlayback,
                              )
                            else if (isBusy)
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 10),
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            else
                              AuroraIconCapsule(
                                tooltip: snapshot.isPlaying ? 'Pause' : 'Play',
                                icon: FluteIcons.play,
                                iconWidget: MorphingPlayPauseIcon(
                                  isPlaying: snapshot.isPlaying,
                                  size: 23,
                                ),
                                size: 38,
                                iconSize: 23,
                                onPressed: () =>
                                    unawaited(controller.togglePlayPause()),
                              ),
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
                    SizedBox(
                      height: 2,
                      child: _MiniPlayerProgressLine(
                        total: total,
                        accentColor: progressColor,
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

class _DefaultMiniArtwork extends StatelessWidget {
  const _DefaultMiniArtwork();

  @override
  Widget build(BuildContext context) {
    final Color surface = Theme.of(context).colorScheme.surface;
    final Color accent = Theme.of(context).colorScheme.primary;
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[Color.lerp(surface, accent, 0.42)!, surface],
        ),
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
      height: 2.5,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ColoredBox(
            color: Theme.of(context).colorScheme.onSurfaceVariant
                .withValues(alpha: 0.22),
          ),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: <Color>[
                    accentColor,
                    Color.lerp(accentColor, Colors.white, 0.55)!,
                  ],
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: accentColor.withValues(alpha: 0.65),
                    blurRadius: 6,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
