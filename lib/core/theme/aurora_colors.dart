import 'package:material_ui/material_ui.dart';

/// Liquid Glass × Living Artwork color tokens combining Apple Music 7.0
/// translucent depth, Spotify vibrancy, and Material 3 Expressive accents.
abstract final class AuroraColors {
  /// Deep midnight-obsidian studio canvas (`#07080F`).
  static const Color studioCanvas = Color(0xFF07080F);

  /// Alias for [studioCanvas] (`#07080F`).
  static const Color obsidianCanvas = studioCanvas;

  /// Alias for [studioCanvas] (`#07080F`).
  static const Color midnightInk = Color(0xFF080B12);

  /// Pure Pitch-Black AMOLED canvas option (`#000000`).
  static const Color pitchBlack = Color(0xFF000000);
  static const Color warmCanvas = Color(0xFF110E0C);
  static const Color warmSurface = Color(0xFF1B1613);
  static const Color warmText = Color(0xFFF7F0E8);
  static const Color warmMuted = Color(0xFFB5A598);
  static const Color warmAccent = Color(0xFFE8A85A);
  static const Color slateCanvas = Color(0xFF10141C);
  static const Color slateSurface = Color(0xFF19202D);
  static const Color slateText = Color(0xFFF4F7FC);
  static const Color slateMuted = Color(0xFF95A2B8);
  static const Color slateAccent = Color(0xFFDCE6F7);

  /// Level 1 translucent obsidian glass surface (`#141724`).
  static const Color surfaceLevel1 = Color(0xFF141724);

  /// Level 2 elevated glass surface (`#1E2235`).
  static const Color surfaceLevel2 = Color(0xFF1E2235);

  /// Raised surface used for cards, menus, and focused controls.
  static const Color surfaceElevated = Color(0xFF202638);

  /// Pressed / hover luminous state (`#282D44`).
  static const Color surfacePressed = Color(0xFF282D44);

  /// Alias for Level 1 glass surface (`#141724`).
  static const Color luxuryGlass = surfaceLevel1;

  /// Alias for Level 1 glass surface (`#141724`).
  static const Color frostedGlass = Color(0xFF131926);

  /// Alias for Level 2 elevated glass surface (`#1E2235`).
  static const Color frostedGlassElevated = surfaceLevel2;

  /// Pure white primary text and primary CTA fill (`#FFFFFF`).
  static const Color studioWhite = Color(0xFFFFFFFF);

  /// Alias for [studioWhite].
  static const Color crispLight = Color(0xFFF4F7FB);

  /// Signature Electric Coral-Rose idle accent (`#FF3B6B`).
  static const Color electricCoralRose = Color(0xFFFF3B6B);

  /// Signature Studio Rose-Indigo idle accent (`#6C5CE7`).
  static const Color studioIndigo = Color(0xFF6C5CE7);

  /// Refined emerald status indicator (`#1ED760`) for checkmarks, active dots,
  /// and live equalizer bars.
  static const Color statusEmerald = Color(0xFF1ED760);

  /// Alias for [statusEmerald] (`#1ED760`).
  static const Color electricMintCyan = Color(0xFF2CF6B3);

  /// Signature Studio Indigo accent (`#6C5CE7`).
  static const Color auroraViolet = Color(0xFF7C5CFF);

  /// Cool silver-grey secondary text (`#B0B4C2`).
  static const Color coolGrey = Color(0xFFB0B4C2);

  /// Alias for [coolGrey].
  static const Color mutedSlate = coolGrey;

  /// Tertiary muted metadata text (`#7A7F94`).
  static const Color tertiaryGrey = Color(0xFF7A7F94);

  /// Structural hairline divider (`Colors.white.withValues(alpha: 0.08)`).
  static const Color hairlineDivider = Color(0x14FFFFFF);

  /// Top-lit Liquid Glass specular sheen (`Colors.white.withValues(alpha: 0.18)`).
  static const Color topSpecularHighlight = Color(0x2EFFFFFF);

  /// Alias for [hairlineDivider].
  static const Color glassBorder = hairlineDivider;

  /// Alias for [hairlineDivider].
  static const Color hairlineBorder = hairlineDivider;

  /// Destructive / error semantic accent.
  static const Color errorCoral = Color(0xFFFF453A);

  /// Rich idle studio indigo-crimson-violet mesh (`#1A1033` -> `#0E162B` -> `#07080F`).
  static const LinearGradient ambientBackgroundGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[Color(0xFF1A1033), Color(0xFF0E162B), studioCanvas],
    stops: <double>[0.0, 0.36, 0.85],
  );

  /// Sculpted luminous cool-pearl gradient for primary CTA pills.
  static const LinearGradient auroraAccentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[studioWhite, Color(0xFFEAEAF2)],
  );

  /// Subtle top-lit surface sheen for elevated Liquid Glass panels.
  static LinearGradient get glassPanelGradient => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      surfaceLevel2.withValues(alpha: 0.82),
      surfaceLevel1.withValues(alpha: 0.74),
    ],
  );
}
