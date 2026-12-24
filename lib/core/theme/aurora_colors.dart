import 'package:material_ui/material_ui.dart';

/// Refined dark tonal color tokens aligned with Flute's monochrome brand mark.
abstract final class AuroraColors {
  /// Base deep obsidian canvas (`#0C0C0E`).
  static const Color studioCanvas = Color(0xFF0C0C0E);

  /// Alias for [studioCanvas] (`#0C0C0E`).
  static const Color obsidianCanvas = studioCanvas;

  /// Alias for [studioCanvas] (`#0C0C0E`).
  static const Color midnightInk = studioCanvas;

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

  /// Level 1 tonal card surface (`#161619`).
  static const Color surfaceLevel1 = Color(0xFF161619);

  /// Level 2 elevated surface (`#202024`).
  static const Color surfaceLevel2 = Color(0xFF202024);

  /// Raised surface used for cards, pills, and menus (`#202024`).
  static const Color surfaceElevated = Color(0xFF202024);

  /// Pressed / active secondary surface (`#2A2A30`).
  static const Color surfacePressed = Color(0xFF2A2A30);

  /// Alias for Level 1 surface (`#161619`).
  static const Color luxuryGlass = surfaceLevel1;

  /// Floating navigation dock surface (`#141418`).
  static const Color frostedGlass = Color(0xFF141418);

  /// Alias for Level 2 elevated surface (`#202024`).
  static const Color frostedGlassElevated = surfaceLevel2;

  /// Pure white primary text and primary CTA fill (`#FFFFFF`).
  static const Color studioWhite = Color(0xFFFFFFFF);

  /// Crisp white foreground alias (`#FFFFFF`).
  static const Color crispLight = studioWhite;

  /// Tonal accents retained for theme compatibility; favor monochrome/tonal UI.
  static const Color electricCoralRose = Color(0xFFE2E2E8);
  static const Color studioIndigo = Color(0xFF2E2E35);
  static const Color electricMintCyan = Color(0xFFFFFFFF);
  static const Color auroraViolet = Color(0xFFA1A1AA);

  /// Emerald checkmark badge (`#1ED760`), reserved strictly for saved ticks.
  static const Color statusEmerald = Color(0xFF1ED760);

  /// Secondary typography color (`#A1A1AA`).
  static const Color coolGrey = Color(0xFFA1A1AA);

  /// Alias for [coolGrey] (`#A1A1AA`).
  static const Color mutedSlate = coolGrey;

  /// Muted tertiary metadata color (`#6E6E77`).
  static const Color tertiaryGrey = Color(0xFF6E6E77);

  /// Whisper-thin structural hairline (`Colors.white.withValues(alpha: 0.07)`).
  static const Color hairlineDivider = Color(0x12FFFFFF);

  /// Subtle floating bar hairline (`Colors.white.withValues(alpha: 0.08)`).
  static const Color topSpecularHighlight = Color(0x14FFFFFF);

  /// Alias for [hairlineDivider].
  static const Color glassBorder = hairlineDivider;

  /// Alias for [hairlineDivider].
  static const Color hairlineBorder = hairlineDivider;

  /// Destructive / error semantic accent.
  static const Color errorCoral = Color(0xFFFF453A);

  /// Subtle top ambient studio gradient (`#18181D` -> `#0C0C0E`).
  static const LinearGradient ambientBackgroundGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[Color(0xFF18181D), studioCanvas],
    stops: <double>[0.0, 0.42],
  );

  /// Solid crisp white primary CTA fill.
  static const LinearGradient auroraAccentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[studioWhite, studioWhite],
  );

  /// Matte elevated panel gradient.
  static LinearGradient get glassPanelGradient => const LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[surfaceLevel2, surfaceLevel1],
  );
}
