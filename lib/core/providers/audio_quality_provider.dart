import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../stream_links/stream_link_models.dart';
import '../security/secure_storage_service.dart';
import 'core_providers.dart';

/// Persists the user's [AudioQualityMode] preference across app launches.
class AudioQualityController extends Notifier<AudioQualityMode> {
  static const String _storageKey = 'flute_audio_quality_mode';

  @override
  AudioQualityMode build() {
    final SecureStorageService storage = ref.watch(
      secureStorageServiceProvider,
    );
    Future<void>.microtask(() async {
      try {
        final String? saved = await storage.read(key: _storageKey);
        if (!ref.mounted) {
          return;
        }
        final AudioQualityMode parsed = AudioQualityMode.fromStorageKey(saved);
        if (parsed != state) {
          state = parsed;
        }
      } catch (_) {
        // Default Balanced / Fast remains active if secure storage cannot read.
      }
    });
    return AudioQualityMode.balanced;
  }

  /// Updates the active audio quality mode and persists it cleanly.
  Future<void> setQualityMode(AudioQualityMode mode) async {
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

/// Provides the active [AudioQualityMode] preference (`Balanced / Fast` default).
final NotifierProvider<AudioQualityController, AudioQualityMode>
audioQualityModeProvider =
    NotifierProvider<AudioQualityController, AudioQualityMode>(
      AudioQualityController.new,
    );
