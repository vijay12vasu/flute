import 'package:material_ui/material_ui.dart';

import '../theme/aurora_colors.dart';

/// Displays an online track's network cover artwork with rounded or circular
/// clipping and a clean Aurora Glass icon fallback on null, loading, or error.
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

    final Widget image = Image.network(
      trimmed,
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: cacheSize == null
          ? (size * 2).ceil()
          : cacheSize!.clamp(1, (size * 2).ceil()),
      cacheHeight: cacheSize == null
          ? (size * 2).ceil()
          : cacheSize!.clamp(1, (size * 2).ceil()),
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
        child: isCircular
            ? ClipOval(
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    child,
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: rimColor, width: 0.5),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            : ClipRRect(
                borderRadius: radius,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    child,
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: radius,
                          border: Border.all(
                            color: showBorder || borderColor != null
                                ? borderColor ?? AuroraColors.glassBorder
                                : rimColor,
                            width: 0.5,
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
