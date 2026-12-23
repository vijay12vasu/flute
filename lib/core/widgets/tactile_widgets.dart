import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

/// A compact play/pause glyph that morphs smoothly with playback state.
class MorphingPlayPauseIcon extends StatelessWidget {
  const MorphingPlayPauseIcon({
    super.key,
    required this.isPlaying,
    this.size = 24,
    this.color,
  });

  final bool isPlaying;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(begin: isPlaying ? 1 : 0, end: isPlaying ? 1 : 0),
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeOutCubic,
    builder: (BuildContext context, double value, Widget? child) =>
        AnimatedIcon(
          icon: AnimatedIcons.play_pause,
          progress: AlwaysStoppedAnimation<double>(value),
          size: size,
          color: color,
        ),
  );
}

/// Subtle tactile spring press feedback (`0.97x` scale on pointer down)
/// implemented with a transparent [Listener] so child [InkWell]s and
/// horizontal swipe gestures never lose gesture arena races.
class AuroraSpringPressable extends StatefulWidget {
  /// Creates an [AuroraSpringPressable].
  const AuroraSpringPressable({
    super.key,
    required this.child,
    this.pressedScale = 0.97,
    this.enabled = true,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;

  @override
  State<AuroraSpringPressable> createState() => _AuroraSpringPressableState();
}

class _AuroraSpringPressableState extends State<AuroraSpringPressable> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (!mounted) {
      return;
    }
    if (!widget.enabled && next) {
      return;
    }
    if (_pressed != next) {
      setState(() => _pressed = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// Unified horizontal swipe wrapper for track rows across Search, Library, and
/// Playlists:
/// - **Swipe Right** (`startToEnd`) -> [onSwipeRight] (e.g. **Play Next**),
/// - **Swipe Left** (`endToStart`) -> [onSwipeLeft] (e.g. **Add to Playlist / Like**).
class AuroraTrackSwipeRow extends StatelessWidget {
  /// Creates an [AuroraTrackSwipeRow].
  const AuroraTrackSwipeRow({
    super.key,
    required this.dismissKey,
    required this.child,
    this.onSwipeRight,
    this.onSwipeLeft,
    this.rightLabel = 'Play Next',
    this.rightIcon = Icons.playlist_play_rounded,
    this.leftLabel = 'Add to Playlist',
    this.leftIcon = Icons.playlist_add_rounded,
    this.enabled = true,
  });

  final Key dismissKey;
  final Widget child;
  final Future<void> Function()? onSwipeRight;
  final Future<void> Function()? onSwipeLeft;
  final String rightLabel;
  final IconData rightIcon;
  final String leftLabel;
  final IconData leftIcon;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled || (onSwipeRight == null && onSwipeLeft == null)) {
      return child;
    }
    final DismissDirection direction;
    if (onSwipeRight != null && onSwipeLeft != null) {
      direction = DismissDirection.horizontal;
    } else if (onSwipeRight != null) {
      direction = DismissDirection.startToEnd;
    } else {
      direction = DismissDirection.endToStart;
    }

    return Dismissible(
      key: dismissKey,
      direction: direction,
      dragStartBehavior: DragStartBehavior.down,
      confirmDismiss: (DismissDirection dir) async {
        if (dir == DismissDirection.startToEnd && onSwipeRight != null) {
          HapticFeedback.selectionClick();
          await onSwipeRight!();
        } else if (dir == DismissDirection.endToStart && onSwipeLeft != null) {
          HapticFeedback.lightImpact();
          await onSwipeLeft!();
        }
        return false;
      },
      background: _SwipeRevealBanner(
        alignment: Alignment.centerLeft,
        color: AuroraColors.electricMintCyan,
        icon: rightIcon,
        label: rightLabel,
        isLeftAligned: true,
      ),
      secondaryBackground: _SwipeRevealBanner(
        alignment: Alignment.centerRight,
        color: AuroraColors.auroraViolet,
        icon: leftIcon,
        label: leftLabel,
        isLeftAligned: false,
      ),
      child: child,
    );
  }
}

class _SwipeRevealBanner extends StatelessWidget {
  const _SwipeRevealBanner({
    required this.alignment,
    required this.color,
    required this.icon,
    required this.label,
    required this.isLeftAligned,
  });

  final AlignmentGeometry alignment;
  final Color color;
  final IconData icon;
  final String label;
  final bool isLeftAligned;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (isLeftAligned) ...<Widget>[
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
          ),
          if (!isLeftAligned) ...<Widget>[
            const SizedBox(width: 8),
            Icon(icon, color: color, size: 20),
          ],
        ],
      ),
    );
  }
}

/// Lightweight 3-bar animated mini equalizer shown on currently playing rows.
class AnimatedMiniEqualizer extends StatefulWidget {
  /// Creates an [AnimatedMiniEqualizer].
  const AnimatedMiniEqualizer({
    super.key,
    required this.isPlaying,
    this.color = AuroraColors.electricMintCyan,
    this.size = 16,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  State<AnimatedMiniEqualizer> createState() => _AnimatedMiniEqualizerState();
}

class _AnimatedMiniEqualizerState extends State<AnimatedMiniEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );

  @override
  void initState() {
    super.initState();
    if (widget.isPlaying) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedMiniEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!widget.isPlaying && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double barW = (widget.size * 0.19).clamp(2.2, 3.6);
    final double gap = (widget.size * 0.14).clamp(1.6, 3.0);

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) {
          final double t = widget.isPlaying ? _controller.value : 0.35;
          final double h1 = widget.size * (0.35 + (t * 0.55));
          final double h2 = widget.size * (0.95 - (t * 0.45));
          final double h3 = widget.size * (0.45 + ((1.0 - t) * 0.50));
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              _bar(barW, h1),
              SizedBox(width: gap),
              _bar(barW, h2),
              SizedBox(width: gap),
              _bar(barW, h3),
            ],
          );
        },
      ),
    );
  }

  Widget _bar(double w, double h) {
    return Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: widget.color,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

/// Smoothly scrolls overflowing single-line song/album titles horizontally
/// after pausing `1.8s`, wrapped in soft left/right edge-fade gradients.
/// Renders as a crisp plain [Text] with zero animation timers when the text
/// already fits inside available width.
class MarqueeText extends StatefulWidget {
  /// Creates a [MarqueeText].
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle? style;
  final TextAlign textAlign;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText>
    with SingleTickerProviderStateMixin {
  AnimationController? _animController;
  Timer? _pauseTimer;
  double _overflowDistance = 0;

  @override
  void dispose() {
    _pauseTimer?.cancel();
    _animController?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _pauseTimer?.cancel();
      _animController?.reset();
      _scheduleLoop();
    }
  }

  void _scheduleLoop() {
    if (_overflowDistance <= 0) {
      return;
    }
    _pauseTimer?.cancel();
    _pauseTimer = Timer(const Duration(milliseconds: 1800), () {
      if (!mounted || _overflowDistance <= 0) {
        return;
      }
      _animController ??= AnimationController(vsync: this);
      final int ms = (_overflowDistance * 28).round().clamp(1400, 9000);
      _animController!.duration = Duration(milliseconds: ms);
      _animController!.forward(from: 0).whenComplete(() {
        if (!mounted) {
          return;
        }
        _pauseTimer = Timer(const Duration(milliseconds: 1200), () {
          if (mounted) {
            _animController?.reverse().whenComplete(() {
              if (mounted) {
                _scheduleLoop();
              }
            });
          }
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle effectiveStyle = DefaultTextStyle.of(context).style
        .merge(widget.style);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!constraints.hasBoundedWidth) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: effectiveStyle,
          );
        }
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.text, style: effectiveStyle),
          maxLines: 1,
          textDirection: Directionality.of(context),
        )..layout();
        final double diff = painter.width - constraints.maxWidth;
        if (diff <= 4) {
          _overflowDistance = 0;
          _pauseTimer?.cancel();
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.textAlign,
            style: effectiveStyle,
          );
        }
        if ((diff - _overflowDistance).abs() > 2) {
          _overflowDistance = diff + 12;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _scheduleLoop();
            }
          });
        }

        final AnimationController? ctrl = _animController;
        return ClipRect(
          child: ShaderMask(
            shaderCallback: (Rect bounds) {
              return const LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: <double>[0.0, 0.04, 0.94, 1.0],
              ).createShader(bounds);
            },
            blendMode: BlendMode.dstIn,
            child: AnimatedBuilder(
              animation: ctrl ?? const AlwaysStoppedAnimation<double>(0),
              builder: (_, _) {
                final double offset = -(ctrl?.value ?? 0.0) * _overflowDistance;
                return Transform.translate(
                  offset: Offset(offset, 0),
                  child: Text(
                    widget.text,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.visible,
                    style: effectiveStyle,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Translucent frosted glass secondary pill CTA (`height: 50`, specular
/// top-lit gradient border, `0.97x` spring press physics). When toggled active,
/// lights up with a vibrant tinted glass fill, glowing accent border, and active
/// accent icon/label.
class AuroraGlassButton extends StatelessWidget {
  /// Creates an [AuroraGlassButton].
  const AuroraGlassButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.isActive = false,
    this.accentColor = AuroraColors.electricCoralRose,
    this.expand = true,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isActive;
  final Color accentColor;
  final bool expand;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final bool isDestructive = accentColor == AuroraColors.errorCoral;
    final Color activeTint = isDestructive
        ? AuroraColors.errorCoral
        : (accentColor == AuroraColors.studioWhite
              ? AuroraColors.studioIndigo
              : accentColor);
    final Color bgColor = !enabled
        ? Colors.white.withValues(alpha: 0.05)
        : (isActive
              ? activeTint.withValues(alpha: 0.24)
              : Colors.white.withValues(alpha: 0.11));
    final Color fgColor = !enabled
        ? AuroraColors.tertiaryGrey
        : (isActive
              ? (isDestructive
                    ? AuroraColors.errorCoral
                    : AuroraColors.studioWhite)
              : (isDestructive
                    ? AuroraColors.errorCoral
                    : AuroraColors.studioWhite));
    final BorderRadius radius = BorderRadius.circular(999);

    return AuroraSpringPressable(
      pressedScale: 0.97,
      enabled: enabled,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 36 : 50),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: bgColor,
            gradient: isActive || !enabled
                ? null
                : LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.white.withValues(alpha: 0.15),
                      Colors.white.withValues(alpha: 0.08),
                    ],
                  ),
            border: Border.all(
              color: isActive
                  ? activeTint.withValues(alpha: 0.72)
                  : Colors.white.withValues(alpha: enabled ? 0.18 : 0.07),
              width: 1.0,
            ),
            boxShadow: isActive && enabled
                ? <BoxShadow>[
                    BoxShadow(
                      color: activeTint.withValues(alpha: 0.26),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              onTap: enabled
                  ? () {
                      HapticFeedback.selectionClick();
                      onPressed!();
                    }
                  : null,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 13 : 18,
                  vertical: compact ? 8 : 13,
                ),
                child: Row(
                  mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    if (icon != null) ...<Widget>[
                      Icon(
                        icon,
                        size: compact ? 15 : 19,
                        color: isActive && !isDestructive
                            ? activeTint
                            : fgColor,
                      ),
                      SizedBox(width: compact ? 5 : 7),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          color: isActive && !isDestructive
                              ? Colors.white
                              : fgColor,
                          fontWeight: FontWeight.w700,
                          fontSize: compact ? 12 : 14,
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

/// Sculptural circular frosted glass icon control (`40x40`, translucent rimmed
/// pill, optional glowing active dot).
class AuroraIconCapsule extends StatelessWidget {
  /// Creates an [AuroraIconCapsule].
  const AuroraIconCapsule({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.isActive = false,
    this.accentColor,
    this.iconColor,
    this.size = 40,
    this.iconSize = 21,
    this.circular = true,
    this.useDarkScrim = false,
    this.iconWidget,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool isActive;
  final Color? accentColor;
  final Color? iconColor;
  final double size;
  final double iconSize;
  final bool circular;
  final bool useDarkScrim;
  final Widget? iconWidget;

  @override
  Widget build(BuildContext context) {
    final Color themeAccent =
        accentColor ?? Theme.of(context).colorScheme.primary;
    final Color themeForeground = Theme.of(context).colorScheme.onSurface;
    final bool enabled = onPressed != null;
    final Color fg = !enabled
        ? Theme.of(context).colorScheme.onSurfaceVariant
        : (iconColor ?? (isActive ? themeAccent : themeForeground));
    final Color fill = useDarkScrim
        ? Colors.black.withValues(alpha: 0.38)
        : (isActive
              ? themeAccent.withValues(alpha: 0.20)
              : Colors.white.withValues(alpha: 0.10));

    Widget control = AuroraSpringPressable(
      pressedScale: 0.92,
      enabled: enabled,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: circular ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: circular ? null : BorderRadius.circular(12),
          color: fill,
          border: Border.all(
            color: isActive
                ? themeAccent.withValues(alpha: 0.55)
                : Colors.white.withValues(alpha: useDarkScrim ? 0.22 : 0.18),
            width: 0.85,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          shape: circular
              ? const CircleBorder()
              : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: circular ? const CircleBorder() : null,
            splashColor: Colors.white.withValues(alpha: 0.14),
            highlightColor: Colors.white.withValues(alpha: 0.08),
            onTap: enabled
                ? () {
                    HapticFeedback.selectionClick();
                    onPressed!();
                  }
                : null,
            child: SizedBox(
              width: size,
              height: size,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  iconWidget ?? Icon(icon, size: iconSize, color: fg),
                  if (isActive && !useDarkScrim) ...<Widget>[
                    const SizedBox(height: 1.5),
                    Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        color: themeAccent,
                        shape: BoxShape.circle,
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: themeAccent.withValues(alpha: 0.8),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      control = Tooltip(message: tooltip!, child: control);
    }
    return control;
  }
}

/// Expanding 260ms save confirmation ring for compact favorite and playlist
/// actions. The child remains interactive while the decoration animates.
class SaveBurstRing extends StatefulWidget {
  const SaveBurstRing({
    super.key,
    required this.active,
    required this.child,
    this.color = AuroraColors.statusEmerald,
    this.duration = const Duration(milliseconds: 260),
  });

  final bool active;
  final Widget child;
  final Color color;
  final Duration duration;

  @override
  State<SaveBurstRing> createState() => _SaveBurstRingState();
}

class _SaveBurstRingState extends State<SaveBurstRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );

  @override
  void didUpdateWidget(covariant SaveBurstRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (widget.active && !oldWidget.active) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    child: widget.child,
    builder: (BuildContext context, Widget? child) {
      final double t = Curves.easeOutBack.transform(_controller.value);
      return Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: <Widget>[
          if (_controller.value > 0 && _controller.value < 1)
            IgnorePointer(
              child: CustomPaint(
                size: const Size(52, 52),
                painter: _SaveBurstPainter(
                  progress: _controller.value,
                  color: widget.color,
                  scale: 0.48 + math.min(t, 1.2) * 0.55,
                ),
              ),
            ),
          child!,
        ],
      );
    },
  );
}

class _SaveBurstPainter extends CustomPainter {
  const _SaveBurstPainter({
    required this.progress,
    required this.color,
    required this.scale,
  });

  final double progress;
  final Color color;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint ring = Paint()
      ..color = color.withValues(alpha: (1 - progress).clamp(0.0, 1.0))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8 * (1 - progress * 0.45);
    final double diameter = size.shortestSide * scale;
    canvas.drawCircle(size.center(Offset.zero), diameter / 2, ring);
  }

  @override
  bool shouldRepaint(covariant _SaveBurstPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.scale != scale;
}

/// Sleek Liquid Glass filter chip (`height: 36`): inactive translucent `white 9%`
/// with subtle `0.8px` specular rim; active solid luminous `#FFFFFF` with
/// `#0A0A0E` `w700` typography and soft elevation shadow.
class AuroraFilterCapsule extends StatelessWidget {
  /// Creates an [AuroraFilterCapsule].
  const AuroraFilterCapsule({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.accentColor,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? accentColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Color accent = accentColor ?? Theme.of(context).colorScheme.primary;
    final Color foreground = Theme.of(context).colorScheme.onSurface;
    final Color onAccent = Theme.of(context).colorScheme.onPrimary;
    final BorderRadius radius = BorderRadius.circular(999);
    return AuroraSpringPressable(
      pressedScale: 0.96,
      child: AnimatedContainer(
        height: compact ? 32 : 36,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          borderRadius: radius,
          color: selected ? accent : Colors.white.withValues(alpha: 0.09),
          border: Border.all(
            color: selected ? accent : Colors.white.withValues(alpha: 0.15),
            width: 0.8,
          ),
          boxShadow: selected
              ? <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 15),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(
                      icon,
                      size: compact ? 13 : 14,
                      color: selected ? onAccent : foreground,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? onAccent : foreground,
                      fontSize: compact ? 11.5 : 12.5,
                      fontWeight: FontWeight.w700,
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
}
