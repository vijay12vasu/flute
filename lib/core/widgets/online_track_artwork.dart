import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

/// Displays an online track's network cover artwork with rounded or circular
/// clipping, DPR-exact decoding, and a clean fallback on null, loading, or error.
class OnlineTrackArtwork extends StatelessWidget {
  /// Creates an [OnlineTrackArtwork].
  const OnlineTrackArtwork({
    super.key,
    required this.artworkUrl,
    required this.size,
    this.borderRadius = 10,
    this.isCircular = false,
    this.cacheSize,
    this.fallbackChild,
    this.borderColor,
    this.showBorder = false,
  });

  final String? artworkUrl;
  final double size;
  final double borderRadius;
  final bool isCircular;
  final int? cacheSize;
  final Widget? fallbackChild;
  final Color? borderColor;
  final bool showBorder;

  @override
  Widget build(BuildContext context) {
    final String trimmed = artworkUrl?.trim() ?? '';
    final Uri? parsed = trimmed.isEmpty ? null : Uri.tryParse(trimmed);
    final bool hasValidUrl =
        parsed != null &&
        parsed.host.trim().isNotEmpty &&
        (parsed.scheme == 'https' || parsed.scheme == 'http');

    final Widget fallback =
        fallbackChild ??
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: AuroraColors.frostedGlassElevated,
            border: showBorder
                ? Border.all(color: borderColor ?? AuroraColors.glassBorder)
                : null,
            shape: isCircular ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isCircular
                ? null
                : BorderRadius.circular(borderRadius),
          ),
          child: Icon(
            Icons.music_note_rounded,
            size: size * 0.48,
            color: AuroraColors.mutedSlate,
          ),
        );

    if (!hasValidUrl) {
      return _frame(fallback);
    }

    final double dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final int targetPx = (size * dpr).round().clamp(1, 1024);
    final int decodePx = cacheSize != null
        ? cacheSize!.clamp(1, targetPx)
        : targetPx;

    final Widget image = Image.network(
      trimmed,
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: decodePx,
      cacheHeight: decodePx,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      loadingBuilder:
          (BuildContext context, Widget child, ImageChunkEvent? progress) {
            if (progress == null) {
              return child;
            }
            return fallback;
          },
      errorBuilder: (_, _, _) => fallback,
    );

    return _frame(image);
  }

  Widget _frame(Widget child) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    final Color rimColor = borderColor ?? Colors.white.withValues(alpha: 0.12);
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            shape: isCircular ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: isCircular ? null : radius,
            border: Border.all(
              color: showBorder || borderColor != null
                  ? borderColor ?? AuroraColors.glassBorder
                  : rimColor,
              width: 0.5,
            ),
          ),
          child: isCircular
              ? ClipOval(child: child)
              : ClipRRect(borderRadius: radius, child: child),
        ),
      ),
    );
  }
}
