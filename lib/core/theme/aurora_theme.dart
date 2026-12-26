import 'package:material_ui/material_ui.dart';

import '../providers/theme_surface_provider.dart';
import 'aurora_colors.dart';

/// Material 3 dark theme definitions for Flute.
abstract final class AuroraTheme {
  /// Primary dark theme (`Matte OLED #09090C`).
  static ThemeData get darkTheme => themeFor(ThemeSurfaceMode.matteOled);

  /// Builds Flute's dark [ThemeData] for the selected visual theme.
  static ThemeData themeFor(ThemeSurfaceMode surfaceMode) {
    final Color background = switch (surfaceMode) {
      ThemeSurfaceMode.amoledNoir => AuroraColors.pitchBlack,
      ThemeSurfaceMode.warmVinyl => AuroraColors.warmCanvas,
      ThemeSurfaceMode.studioSlate => AuroraColors.slateCanvas,
      ThemeSurfaceMode.midnightLiquid => AuroraColors.studioCanvas,
    };
    final Color surface = switch (surfaceMode) {
      ThemeSurfaceMode.amoledNoir => const Color(0xFF121215),
      ThemeSurfaceMode.warmVinyl => AuroraColors.warmSurface,
      ThemeSurfaceMode.studioSlate => AuroraColors.slateSurface,
      ThemeSurfaceMode.midnightLiquid => AuroraColors.surfaceLevel1,
    };
    final Color elevatedSurface = switch (surfaceMode) {
      ThemeSurfaceMode.amoledNoir => const Color(0xFF1B1B20),
      ThemeSurfaceMode.warmVinyl => Color.lerp(
        AuroraColors.warmSurface,
        AuroraColors.warmText,
        0.055,
      )!,
      ThemeSurfaceMode.studioSlate => Color.lerp(
        AuroraColors.slateSurface,
        AuroraColors.slateText,
        0.045,
      )!,
      ThemeSurfaceMode.midnightLiquid => AuroraColors.surfaceElevated,
    };
    final Color textColor = surfaceMode == ThemeSurfaceMode.warmVinyl
        ? AuroraColors.warmText
        : surfaceMode == ThemeSurfaceMode.studioSlate
        ? AuroraColors.slateText
        : AuroraColors.studioWhite;
    final Color mutedColor = surfaceMode == ThemeSurfaceMode.warmVinyl
        ? AuroraColors.warmMuted
        : surfaceMode == ThemeSurfaceMode.studioSlate
        ? AuroraColors.slateMuted
        : AuroraColors.coolGrey;
    final Color accentColor = surfaceMode == ThemeSurfaceMode.warmVinyl
        ? AuroraColors.warmAccent
        : surfaceMode == ThemeSurfaceMode.studioSlate
        ? AuroraColors.slateAccent
        : AuroraColors.studioWhite;

    final ColorScheme colorScheme = ColorScheme.dark(
      primary: accentColor,
      onPrimary: background,
      secondary: AuroraColors.coolGrey,
      onSecondary: background,
      surface: surface,
      onSurface: textColor,
      onSurfaceVariant: mutedColor,
      error: AuroraColors.errorCoral,
      onError: AuroraColors.studioWhite,
      outline: AuroraColors.hairlineDivider,
    );

    final Color sheetBg = switch (surfaceMode) {
      ThemeSurfaceMode.amoledNoir => const Color(0xFF0A0A0A),
      ThemeSurfaceMode.warmVinyl => AuroraColors.warmSurface,
      ThemeSurfaceMode.studioSlate => AuroraColors.slateSurface,
      ThemeSurfaceMode.midnightLiquid => const Color(0xFF141418),
    };

    const List<String> fontFallback = <String>['sans-serif'];

    final TextTheme baseTextTheme = TextTheme(
      displaySmall: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.8,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      headlineLarge: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 28,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.8,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      headlineMedium: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 26,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.7,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      titleLarge: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      titleMedium: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontSize: 15,
        height: 1.4,
      ),
      bodyMedium: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: mutedColor,
        fontSize: 13,
        fontWeight: FontWeight.w400,
        height: 1.4,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      labelLarge: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: textColor,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      bodySmall: TextStyle(
        fontFamily: 'PlusJakartaSans',
        fontFamilyFallback: fontFallback,
        color: mutedColor.withValues(alpha: 0.78),
        fontSize: 12,
        height: 1.25,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: 'PlusJakartaSans',
      colorScheme: colorScheme,
      scaffoldBackgroundColor: background,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      textTheme: baseTextTheme.apply(
        bodyColor: textColor,
        displayColor: textColor,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: textColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(
            color: AuroraColors.hairlineDivider,
            width: 0.75,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: sheetBg,
        modalBackgroundColor: sheetBg,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        showDragHandle: true,
        dragHandleColor: Colors.white.withValues(alpha: 0.22),
        dragHandleSize: const Size(36, 4),
        modalBarrierColor: Colors.black.withValues(alpha: 0.60),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.transparent,
        height: 60,
        indicatorColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith<IconThemeData>((states) {
          final bool selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? AuroraColors.studioWhite : mutedColor,
            size: 24,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>((states) {
          final bool selected = states.contains(WidgetState.selected);
          return TextStyle(
            color: selected ? AuroraColors.studioWhite : mutedColor,
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          );
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accentColor,
          foregroundColor: background,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: textColor,
          backgroundColor: elevatedSurface,
          side: const BorderSide(
            color: AuroraColors.hairlineDivider,
            width: 0.75,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AuroraColors.hairlineDivider,
        thickness: 0.75,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceMode == ThemeSurfaceMode.midnightLiquid
            ? const Color(0xFF1A1A1F)
            : surface,
        hintStyle: TextStyle(color: mutedColor),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(
            color: AuroraColors.topSpecularHighlight,
            width: 0.75,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(
            color: AuroraColors.topSpecularHighlight,
            width: 0.75,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: Colors.white.withValues(alpha: 0.16),
            width: 1.0,
          ),
        ),
      ),
    );
  }
}
