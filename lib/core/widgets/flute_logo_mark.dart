import 'package:material_ui/material_ui.dart';

/// Flute's violet layered-wave eighth-note brand mark.
class FluteLogoMark extends StatelessWidget {
  /// Creates an [FluteLogoMark].
  const FluteLogoMark({super.key, this.size = 76, this.glowStrength = 1});

  final double size;
  final double glowStrength;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: Image.asset(
        'assets/branding/flute_mark.png',
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
      ),
    );
  }
}
