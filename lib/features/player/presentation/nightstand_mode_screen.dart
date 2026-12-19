import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';

/// Pure OLED Desk / Nightstand **"Vinyl & Clock"** ambient mode with spinning
/// album record art, crisp live tabular clock, swipe-to-skip, Play/Pause tap,
/// and automatic `FLAG_KEEP_SCREEN_ON` wakelock while open.
class NightstandModeScreen extends ConsumerStatefulWidget {
  /// Creates a [NightstandModeScreen].
  const NightstandModeScreen({super.key});

  @override
  ConsumerState<NightstandModeScreen> createState() =>
      _NightstandModeScreenState();
}

class _NightstandModeScreenState extends ConsumerState<NightstandModeScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _vinylController = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );
  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    unawaited(NativeDeviceFeatures.instance.setKeepScreenOn(true));
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
      }
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _vinylController.dispose();
    unawaited(NativeDeviceFeatures.instance.setKeepScreenOn(false));
    super.dispose();
  }

  String _formatClock(DateTime dt) {
    final int h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final String m = dt.minute.toString().padLeft(2, '0');
    final String period = dt.hour >= 12 ? 'PM' : 'AM';
    return '$h:$m $period';
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(
      playbackControllerProvider.select(
        (s) => (track: s.currentTrack, isPlaying: s.isPlaying),
      ),
    );
    final PlayableTrack? track = snapshot.track;
    final PlaybackController controller = ref.read(
      playbackControllerProvider.notifier,
    );

    if (snapshot.isPlaying) {
      if (!_vinylController.isAnimating) {
        _vinylController.repeat();
      }
    } else {
      if (_vinylController.isAnimating) {
        _vinylController.stop(canceled: false);
      }
    }

    final Color accent =
        ref.watch(artworkAccentColorProvider(track?.artworkUrl)).value ??
        AuroraColors.electricMintCyan;

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          controller.togglePlayPause();
        },
        onHorizontalDragEnd: (DragEndDetails details) {
          final double v = details.primaryVelocity ?? 0;
          if (v < -300) {
            HapticFeedback.lightImpact();
            controller.skipToNext();
          } else if (v > 300) {
            HapticFeedback.lightImpact();
            controller.skipToPrevious();
          }
        },
        onVerticalDragEnd: (DragEndDetails details) {
          if ((details.primaryVelocity ?? 0) > 360) {
            Navigator.of(context).pop();
          }
        },
        child: SafeArea(
          child: Stack(
            children: <Widget>[
              Positioned(
                top: 8,
                right: 10,
                child: IconButton(
                  tooltip: 'Exit Nightstand Mode',
                  icon: const Icon(
                    Icons.close_rounded,
                    color: AuroraColors.mutedSlate,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _formatClock(_now),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 44,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -1.5,
                          fontFeatures: tabularNumericFeatures,
                        ),
                      ),
                      const SizedBox(height: 22),
                      AnimatedBuilder(
                        animation: _vinylController,
                        builder: (BuildContext context, Widget? child) {
                          return Transform.rotate(
                            angle: _vinylController.value * 2 * math.pi,
                            child: child,
                          );
                        },
                        child: Container(
                          width: 210,
                          height: 210,
                          padding: const EdgeInsets.all(26),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xFF141418),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: accent.withValues(alpha: 0.28),
                                blurRadius: 36,
                              ),
                            ],
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.12),
                              width: 1.5,
                            ),
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: <Widget>[
                              OnlineTrackArtwork(
                                artworkUrl: track?.artworkUrl,
                                size: 156,
                                isCircular: true,
                                cacheSize: 320,
                              ),
                              Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.black,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.35),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        track?.title ?? 'Nothing Playing',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (track?.artist?.trim().isNotEmpty ??
                          false) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          track!.artist!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: AuroraColors.mutedSlate,
                            fontSize: 14,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        snapshot.isPlaying
                            ? 'Tap to pause • Swipe left/right to skip'
                            : 'Paused • Tap anywhere to resume',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AuroraColors.mutedSlate.withValues(
                            alpha: 0.72,
                          ),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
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
