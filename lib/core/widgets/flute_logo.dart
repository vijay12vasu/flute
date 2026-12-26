import 'package:material_ui/material_ui.dart';

import 'flute_logo_mark.dart';

/// Brand mark widget displaying Flute's violet layered-wave eighth-note emblem.
class FluteLogo extends StatelessWidget {
  /// Creates an [FluteLogo].
  const FluteLogo({super.key, this.size = 76, this.glowStrength = 1.0});

  /// Square layout dimension of the mark.
  final double size;

  /// Multiplier (`0.0` to `1.5`) controlling the outer neon halo.
  final double glowStrength;

  @override
  Widget build(BuildContext context) {
    return FluteLogoMark(size: size, glowStrength: glowStrength);
  }
}
