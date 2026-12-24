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

/// Living Atmospheric Backdrop combining obsidian `#0C0C0E` with a top 40%
/// ambient studio gradient when idle or a crossfaded album-art color wash
/// when playing, while preserving Pure Pitch-Black AMOLED (`#000000`).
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
    final bool hasActiveWash = hasArt || artworkWash != null;
    final ThemeData theme = Theme.of(context);
    final Color canvas = theme.scaffoldBackgroundColor;
    final Color topTint = artworkWash ?? const Color(0xFF18181D);
    final double washHeight = MediaQuery.sizeOf(context).height * 0.42;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ColoredBox(color: canvas),
        // Subtle idle studio gradient or smooth 350ms active artwork wash
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: washHeight,
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    hasActiveWash
                        ? Color.lerp(canvas, topTint, 0.30)!
                        : (canvas == AuroraColors.studioCanvas
                              ? const Color(0xFF18181D)
                              : Color.lerp(
                                  canvas,
                                  theme.colorScheme.surface,
                                  0.45,
                                )!),
                    hasActiveWash
                        ? Color.lerp(canvas, topTint, 0.11)!
                        : Color.lerp(canvas, const Color(0xFF18181D), 0.25)!,
                    canvas,
                  ],
                  stops: const <double>[0.0, 0.46, 1.0],
                ),
              ),
            ),
          ),
        ),
        // Soft blurred album art along the top 40% when a track is active
        if (hasArt)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: washHeight,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.22,
                child: ShaderMask(
                  shaderCallback: (Rect bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.white,
                      Color(0x99FFFFFF),
                      Colors.transparent,
                    ],
                    stops: <double>[0.0, 0.44, 1.0],
                  ).createShader(bounds),
                  blendMode: BlendMode.dstIn,
                  child: RepaintBoundary(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 350),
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

/// Smooth top safe-area fade dissolving scrolling lists underneath the
/// Android status bar without clipping.
class StatusBarScrollScrim extends StatelessWidget {
  /// Creates a [StatusBarScrollScrim].
  const StatusBarScrollScrim({super.key});

  @override
  Widget build(BuildContext context) {
    final double topInset = MediaQuery.paddingOf(context).top;
    if (topInset <= 0) {
      return const SizedBox.shrink();
    }
    final Color canvas = Theme.of(context).scaffoldBackgroundColor;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: topInset + 16,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[canvas, canvas.withValues(alpha: 0.0)],
              stops: const <double>[0.45, 1.0],
            ),
          ),
        ),
      ),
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

/// Elevated tonal surface card with hairline edge.
/// Keeps `useBackdropBlur = false` inside scrolling rows for smooth 120Hz.
class AuroraGlassCard extends StatelessWidget {
  /// Creates an [AuroraGlassCard].
  const AuroraGlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.borderRadius = 14,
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
        ? (themeSurface == AuroraColors.surfaceLevel1
              ? AuroraColors.surfaceLevel2
              : Color.lerp(themeSurface, Colors.white, 0.06)!)
        : themeSurface;

    Widget inner = DecoratedBox(
      decoration: BoxDecoration(
        color: baseFill,
        borderRadius: radius,
        border: showBorder
            ? Border.all(
                color: Colors.white.withValues(
                  alpha: highlighted ? 0.12 : 0.07,
                ),
                width: 0.75,
              )
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          highlightColor: AuroraColors.surfacePressed.withValues(alpha: 0.65),
          splashColor: Colors.white.withValues(alpha: 0.07),
          onTap: onTap,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );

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
      child: ClipRRect(borderRadius: radius, child: inner),
    );
  }
}

/// Primary CTA pill (`#FFFFFF` fill with bold `#0C0C0E` text/icon).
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
        ? AuroraColors.studioCanvas
        : AuroraColors.tertiaryGrey;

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
          Icon(icon, size: 20, color: fg),
        if (isLoading || icon != null) const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: 15,
              letterSpacing: -0.1,
            ),
          ),
        ),
      ],
    );

    return AuroraSpringPressable(
      pressedScale: 0.97,
      enabled: enabled,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: enabled
                ? AuroraColors.studioWhite
                : AuroraColors.surfaceLevel2,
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
                  horizontal: 20,
                  vertical: 12.5,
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

/// Compact tonal status badge or inline secondary action pill.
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
          color: AuroraColors.surfaceLevel2,
          borderRadius: radius,
          border: Border.all(color: AuroraColors.hairlineDivider, width: 0.75),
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(icon, size: 14, color: fg),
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

/// Layered matte overlay surface for floating docks, mini-player, and sheets.
class AuroraLiquidGlassOverlay extends StatelessWidget {
  /// Creates an [AuroraLiquidGlassOverlay].
  const AuroraLiquidGlassOverlay({
    super.key,
    required this.child,
    this.borderRadius = 22,
    this.tintColor,
    this.sigma = 0,
    this.padding = EdgeInsets.zero,
    this.fillAlpha = 0.96,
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
    final Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        color: base.withValues(alpha: fillAlpha),
        borderRadius: radius,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.08),
          width: 0.75,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding, child: child),
      ),
    );
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.36),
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
