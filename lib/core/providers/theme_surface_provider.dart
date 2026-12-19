import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../security/secure_storage_service.dart';
import 'core_providers.dart';

/// Dark canvas surface mode persisted cleanly across sessions.
enum ThemeSurfaceMode {
  midnightLiquid('midnight_liquid', 'Midnight Liquid'),
  amoledNoir('true_black', 'AMOLED Noir'),
  warmVinyl('warm_vinyl', 'Warm Vinyl'),
  studioSlate('studio_slate', 'Studio Slate');

  /// Backwards-compatible name used by earlier builds and widget tests.
  static const ThemeSurfaceMode matteOled = midnightLiquid;

  /// Backwards-compatible name used by earlier builds and widget tests.
  static const ThemeSurfaceMode trueBlack = amoledNoir;

  const ThemeSurfaceMode(this.storageKey, this.label);

  final String storageKey;
  final String label;

  /// Parses [storageKey], defaulting to [ThemeSurfaceMode.matteOled].
  static ThemeSurfaceMode fromStorageKey(String? raw) {
    for (final ThemeSurfaceMode mode in values) {
      if (mode.storageKey == raw) {
        return mode;
      }
    }
    if (raw == 'matte_oled') return ThemeSurfaceMode.midnightLiquid;
    if (raw == 'true_black') return ThemeSurfaceMode.amoledNoir;
    return ThemeSurfaceMode.midnightLiquid;
  }
}

/// Manages the user's dark surface mode (`Matte OLED` vs `Pure Pitch Black`).
class ThemeSurfaceController extends Notifier<ThemeSurfaceMode> {
  static const String _storageKey = 'flute_theme_surface_mode';

  @override
  ThemeSurfaceMode build() {
    final SecureStorageService storage = ref.watch(
      secureStorageServiceProvider,
    );
    Future<void>.microtask(() async {
      try {
        final String? saved = await storage.read(key: _storageKey);
        if (!ref.mounted) {
          return;
        }
        final ThemeSurfaceMode parsed = ThemeSurfaceMode.fromStorageKey(saved);
        if (parsed != state) {
          state = parsed;
        }
      } catch (_) {
        // Default Matte OLED remains active if storage read fails.
      }
    });
    return ThemeSurfaceMode.midnightLiquid;
  }

  /// Updates the active [ThemeSurfaceMode] and persists it cleanly.
  Future<void> setSurfaceMode(ThemeSurfaceMode mode) async {
    state = mode;
    try {
      await ref
          .read(secureStorageServiceProvider)
          .write(key: _storageKey, value: mode.storageKey);
    } catch (_) {
      // Non-fatal persistence fallback.
    }
  }
}

/// Provides the active [ThemeSurfaceMode] (`matteOled` vs `trueBlack`).
final NotifierProvider<ThemeSurfaceController, ThemeSurfaceMode>
themeSurfaceModeProvider =
    NotifierProvider<ThemeSurfaceController, ThemeSurfaceMode>(
      ThemeSurfaceController.new,
    );
