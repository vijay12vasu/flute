import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/playback_providers.dart';
import '../theme/artwork_accent_extractor.dart';
import '../theme/aurora_colors.dart';
import 'online_track_artwork.dart';
import 'tactile_widgets.dart';

export 'tactile_widgets.dart';

/// Paints a crisp Liquid Glass specular gradient rim (`topLeft` light catch ->
/// `center` subtle sheen -> `bottomRight` reflection).
class AuroraSpecularBorderPainter extends CustomPainter {
  /// Creates an [AuroraSpecularBorderPainter].
  const AuroraSpecularBorderPainter({
    required this.borderRadius,
    this.strokeWidth = 1.0,
    this.topAlpha = 0.28,
    this.midAlpha = 0.08,
    this.bottomAlpha = 0.16,
    this.tintColor,
  });

  final double borderRadius;
  final double strokeWidth;
  final double topAlpha;
  final double midAlpha;
  final double bottomAlpha;
  final Color? tintColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    final RRect rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth * 0.5),
      Radius.circular(borderRadius),
    );
    final Color base = tintColor ?? Colors.white;
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          base.withValues(alpha: topAlpha),
          Colors.white.withValues(alpha: midAlpha),
          base.withValues(alpha: bottomAlpha),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant AuroraSpecularBorderPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.topAlpha != topAlpha ||
      oldDelegate.midAlpha != midAlpha ||
      oldDelegate.bottomAlpha != bottomAlpha ||
      oldDelegate.tintColor != tintColor;
}

/// Living Cinematic Backdrop combining deep midnight-obsidian `#07080F` with
/// a full-bleed blurred album-art canvas (`sigma: 65`, blended smoothly into
/// `#07080F`) or a lush studio indigo-crimson-violet mesh when idle, while
/// preserving Pure Pitch-Black AMOLED (`#000000`) when toggled in Settings.
class FlutePageBackdrop extends StatelessWidget {
  /// Creates an [FlutePageBackdrop].
  const FlutePageBackdrop({
    super.key,
    required this.child,
    this.accentOverride,
    this.artworkUrlOverride,
  });

  final Widget child;
  final Color? accentOverride;
  final String? artworkUrlOverride;

  @override
  Widget build(BuildContext context) {
    final Color canvas = Theme.of(context).scaffoldBackgroundColor;
    if (canvas == AuroraColors.pitchBlack) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const ColoredBox(color: AuroraColors.pitchBlack),
          child,
        ],
      );
    }

    if (accentOverride != null ||
        artworkUrlOverride != null ||
        context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() ==
            null) {
      return _AtmosphericGradientStack(
        artworkWash: accentOverride,
        artworkUrl: artworkUrlOverride,
        child: child,
      );
    }

    return _ReactiveAtmosphericBackdrop(child: child);
  }
}

class _ReactiveAtmosphericBackdrop extends ConsumerWidget {
  const _ReactiveAtmosphericBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? artworkUrl = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack?.artworkUrl),
    );
    final Color? albumAccent = artworkUrl == null
        ? null
        : ref.watch(artworkAccentColorProvider(artworkUrl)).value;

    return _AtmosphericGradientStack(
      artworkWash: albumAccent,
      artworkUrl: artworkUrl,
      child: child,
    );
  }
}

class _AtmosphericGradientStack extends StatelessWidget {
  const _AtmosphericGradientStack({
    required this.artworkWash,
    required this.artworkUrl,
    required this.child,
  });

  final Color? artworkWash;
  final String? artworkUrl;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final String? cleanArt = artworkUrl?.trim();
    final bool hasArt = cleanArt != null && cleanArt.isNotEmpty;
    final ThemeData theme = Theme.of(context);
    final Color canvas = theme.scaffoldBackgroundColor;
    final Color primary = theme.colorScheme.primary;
    final Color secondary = theme.colorScheme.secondary;
    final Color primaryGlow = artworkWash ?? AuroraColors.studioIndigo;
    final Color secondaryGlow = artworkWash ?? AuroraColors.electricCoralRose;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ColoredBox(color: canvas),
        // Lush studio indigo-crimson-violet aurora mesh (or active artwork wash)
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 600),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.45, -0.75),
                  radius: 1.35,
                  colors: <Color>[
                    (hasArt ? primaryGlow : primary).withValues(
                      alpha: hasArt ? 0.34 : 0.34,
                    ),
                    (hasArt ? secondaryGlow : secondary).withValues(
                      alpha: hasArt ? 0.16 : 0.20,
                    ),
                    canvas.withValues(alpha: 0.0),
                  ],
                  stops: const <double>[0.0, 0.42, 0.88],
                ),
              ),
            ),
          ),
        ),
        if (!hasArt && artworkWash == null)
          Positioned(
            top: -40,
            right: -60,
            width: 300,
            height: 280,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    colors: <Color>[
                      AuroraColors.electricCoralRose.withValues(alpha: 0.16),
                      canvas.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
        // Real heavily blurred album artwork when playing
        if (hasArt)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 460,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.34,
                child: ShaderMask(
                  shaderCallback: (Rect bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.white,
                      Color(0xBBFFFFFF),
                      Colors.transparent,
                    ],
                    stops: <double>[0.0, 0.42, 1.0],
                  ).createShader(bounds),
                  blendMode: BlendMode.dstIn,
                  child: RepaintBoundary(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 600),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeOutCubic,
                      child: ImageFiltered(
                        key: ValueKey<String>(cleanArt),
                        imageFilter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: OnlineTrackArtwork(
                          artworkUrl: cleanArt,
                          size: 32,
                          borderRadius: 0,
                          cacheSize: 32,
                          fallbackChild: const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        child,
      ],
    );
  }
}

/// Primary Flute backdrop wrapper delegating to [FlutePageBackdrop].
class AuroraScaffoldBackground extends StatelessWidget {
  /// Creates an [AuroraScaffoldBackground].
  const AuroraScaffoldBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FlutePageBackdrop(child: child);
  }
}

/// Elevated translucent active-theme surface with sheen, a fine rim, and shadow.
/// Keeps `useBackdropBlur = false` inside scrolling rows for smooth 120fps.
class AuroraGlassCard extends StatelessWidget {
  /// Creates an [AuroraGlassCard].
  const AuroraGlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.borderRadius = 18,
    this.useBackdropBlur = false,
    this.highlighted = false,
    this.showBorder = true,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final bool useBackdropBlur;
  final bool highlighted;
  final bool showBorder;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    final Color themeSurface = Theme.of(context).colorScheme.surface;
    final Color baseFill = highlighted
        ? Color.lerp(
            themeSurface,
            Theme.of(context).colorScheme.primary,
            0.12,
          )!.withValues(alpha: 0.82)
        : themeSurface.withValues(alpha: 0.74);

    Widget inner = DecoratedBox(
      decoration: BoxDecoration(
        color: baseFill,
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(alpha: highlighted ? 0.08 : 0.055),
            Colors.transparent,
          ],
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          highlightColor: Color.lerp(
            themeSurface,
            Theme.of(context).colorScheme.primary,
            0.24,
          )!.withValues(alpha: 0.6),
          splashColor: Colors.white.withValues(alpha: 0.07),
          onTap: onTap,
          child: Material(
            type: MaterialType.transparency,
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );

    if (showBorder) {
      inner = CustomPaint(
        foregroundPainter: AuroraSpecularBorderPainter(
          borderRadius: borderRadius,
          strokeWidth: 1.0,
          topAlpha: highlighted ? 0.24 : 0.16,
          midAlpha: 0.05,
          bottomAlpha: highlighted ? 0.12 : 0.04,
        ),
        child: inner,
      );
    }

    if (useBackdropBlur) {
      inner = ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: inner,
        ),
      );
    }

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(borderRadius: radius, child: inner),
      ),
    );
  }
}

/// Sculpted luminous primary CTA pill with active-theme foreground and shadow.
class AuroraAccentButton extends StatelessWidget {
  /// Creates an [AuroraAccentButton].
  const AuroraAccentButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.isLoading = false,
    this.expand = true,
    this.accentColor,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;
  final bool expand;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null && !isLoading;
    final Color fg = enabled
        ? Theme.of(context).colorScheme.onPrimary
        : AuroraColors.tertiaryGrey;
    final Color glow = accentColor ?? Colors.white;

    final Widget content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (isLoading)
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: fg),
          )
        else if (icon != null)
          Icon(icon, size: 21, color: fg),
        if (isLoading || icon != null) const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 15,
              letterSpacing: -0.1,
            ),
          ),
        ),
      ],
    );

    return AuroraSpringPressable(
      pressedScale: 0.96,
      enabled: enabled,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: enabled
                ? (accentColor != null
                      ? LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: <Color>[
                            Color.lerp(accentColor, Colors.white, 0.72)!,
                            Color.lerp(accentColor, Colors.white, 0.55)!,
                          ],
                        )
                      : AuroraColors.auroraAccentGradient)
                : null,
            color: enabled ? null : Theme.of(context).colorScheme.surface,
            boxShadow: enabled
                ? <BoxShadow>[
                    BoxShadow(
                      color: glow.withValues(alpha: 0.24),
                      blurRadius: 10,
                      offset: const Offset(0, 6),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: enabled
                  ? () {
                      HapticFeedback.selectionClick();
                      onPressed!();
                    }
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 13.5,
                ),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sleek frosted glass pill used for status badges and quick inline CTAs.
class AuroraGlassPill extends StatelessWidget {
  /// Creates an [AuroraGlassPill].
  const AuroraGlassPill({
    super.key,
    required this.label,
    this.icon,
    this.accentColor,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final Color? accentColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Color fg = accentColor ?? AuroraColors.studioWhite;
    final BorderRadius radius = BorderRadius.circular(999);

    return AuroraSpringPressable(
      pressedScale: 0.97,
      enabled: onTap != null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: radius,
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.18),
            width: 0.8,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 13,
                vertical: 7.5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(icon, size: 15, color: fg),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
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
  }
}

/// Crisp Aurora Glass overlay surface for floating docks, pills, and sheets.
class AuroraLiquidGlassOverlay extends StatelessWidget {
  /// Creates an [AuroraLiquidGlassOverlay].
  const AuroraLiquidGlassOverlay({
    super.key,
    required this.child,
    this.borderRadius = 22,
    this.tintColor,
    this.sigma = 0,
    this.padding = EdgeInsets.zero,
    this.fillAlpha = 0.95,
  });

  final Widget child;
  final double borderRadius;
  final Color? tintColor;
  final double sigma;
  final EdgeInsetsGeometry padding;
  final double fillAlpha;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    final Color base = tintColor ?? Theme.of(context).colorScheme.surface;
    Widget surface = CustomPaint(
      foregroundPainter: AuroraSpecularBorderPainter(
        borderRadius: borderRadius,
        strokeWidth: 0.8,
        topAlpha: 0.12,
        midAlpha: 0.04,
        bottomAlpha: 0.08,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: base.withValues(alpha: fillAlpha),
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              Colors.white.withValues(alpha: 0.07),
              Colors.transparent,
            ],
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
    if (sigma > 0) {
      surface = BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: sigma.clamp(0.0, 8.0),
          sigmaY: sigma.clamp(0.0, 8.0),
        ),
        child: surface,
      );
    }
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.42),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(borderRadius: radius, child: surface),
      ),
    );
  }
}

/// Adaptive top/bottom dark contrast gradient protecting crisp white controls
/// and typography over bright or pure-white album artwork.
class AuroraContrastGuardOverlay extends StatelessWidget {
  /// Creates an [AuroraContrastGuardOverlay].
  const AuroraContrastGuardOverlay({
    super.key,
    required this.isBrightCover,
    this.borderRadius = 0,
  });

  final bool isBrightCover;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final double edgeOpacity = isBrightCover ? 0.62 : 0.24;
    final double centerOpacity = isBrightCover ? 0.16 : 0.0;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius > 0
              ? BorderRadius.circular(borderRadius)
              : null,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              Colors.black.withValues(alpha: edgeOpacity),
              Colors.black.withValues(alpha: centerOpacity),
              Colors.black.withValues(alpha: edgeOpacity),
            ],
            stops: const <double>[0.0, 0.45, 1.0],
          ),
        ),
      ),
    );
  }
}
