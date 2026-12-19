import 'package:material_ui/material_ui.dart';

import '../providers/theme_surface_provider.dart';
import 'aurora_colors.dart';

/// Material 3 theme definition for Flute's Flagship OLED & AMOLED design language.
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
      ThemeSurfaceMode.amoledNoir => const Color(0xFF101014),
      ThemeSurfaceMode.warmVinyl => AuroraColors.warmSurface,
      ThemeSurfaceMode.studioSlate => AuroraColors.slateSurface,
      ThemeSurfaceMode.midnightLiquid => AuroraColors.surfaceLevel1,
    };
    final Color elevatedSurface = switch (surfaceMode) {
      ThemeSurfaceMode.amoledNoir => const Color(0xFF17171D),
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
        : AuroraColors.statusEmerald;

    final ColorScheme colorScheme = ColorScheme.dark(
      primary: accentColor,
      onPrimary: background,
      secondary: textColor,
      onSecondary: background,
      surface: surface,
      onSurface: textColor,
      onSurfaceVariant: mutedColor,
      error: AuroraColors.errorCoral,
      onError: AuroraColors.studioWhite,
      outline: AuroraColors.hairlineDivider,
    );

    final TextTheme baseTextTheme = TextTheme(
      displaySmall: TextStyle(
        fontFamilyFallback: <String>['Plus Jakarta Sans', 'sans-serif'],
        color: textColor,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      headlineMedium: TextStyle(
        fontFamilyFallback: <String>['Plus Jakarta Sans', 'sans-serif'],
        color: textColor,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      titleLarge: TextStyle(
        fontFamilyFallback: <String>['Plus Jakarta Sans', 'sans-serif'],
        color: textColor,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      titleMedium: TextStyle(
        color: textColor,
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
      bodyLarge: TextStyle(color: textColor, fontSize: 15, height: 1.4),
      bodyMedium: TextStyle(
        color: mutedColor.withValues(alpha: 0.62),
        fontSize: 13,
        fontWeight: FontWeight.w400,
        height: 1.4,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      labelLarge: TextStyle(
        color: textColor,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
      bodySmall: TextStyle(
        color: mutedColor.withValues(alpha: 0.62),
        fontSize: 11,
        height: 1.25,
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: background,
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
        color: elevatedSurface.withValues(alpha: 0.92),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: textColor.withValues(alpha: 0.09),
            width: 0.8,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        modalBackgroundColor: surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        showDragHandle: true,
        dragHandleColor: Colors.white.withValues(alpha: 0.34),
        dragHandleSize: const Size(38, 4),
        modalBarrierColor: Colors.black.withValues(alpha: 0.58),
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
          backgroundColor: surface.withValues(alpha: 0.75),
          side: BorderSide(
            color: textColor.withValues(alpha: 0.14),
            width: 0.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: AuroraColors.hairlineDivider,
        thickness: 0.5,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface.withValues(alpha: 0.86),
        hintStyle: TextStyle(color: mutedColor),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: Colors.white.withValues(alpha: 0.14),
            width: 0.8,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: Colors.white.withValues(alpha: 0.14),
            width: 0.8,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: Colors.white.withValues(alpha: 0.32),
            width: 1.0,
          ),
        ),
      ),
    );
  }
}
