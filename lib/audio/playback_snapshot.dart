import 'package:flutter/foundation.dart';

import 'audio_player_adapter.dart';
import 'playable_track.dart';
import 'queue_manager.dart';

export 'audio_player_adapter.dart' show FluteProcessingState;

/// Immutable snapshot of Flute's playback, queue, and transport state.
@immutable
class FlutePlaybackSnapshot {
  /// Creates an [FlutePlaybackSnapshot].
  const FlutePlaybackSnapshot({
    this.currentTrack,
    this.queue = const <PlayableTrack>[],
    this.currentIndex = -1,
    this.activeQueueContextId,
    this.processingState = FluteProcessingState.idle,
    this.isPlaying = false,
    this.position = Duration.zero,
    this.bufferedPosition = Duration.zero,
    this.duration,
    this.shuffleEnabled = false,
    this.repeatMode = FluteRepeatMode.off,
    this.playbackSpeed = 1.0,
    this.sleepTimerRemaining,
    this.sleepTimerEndOfTrack = false,
    this.errorMessage,
    this.noticeMessage,
    this.canRetryNetwork = false,
    this.crossfadeSeconds = 0,
    this.skipSilenceEnabled = false,
    this.volumeNormalizationEnabled = false,
    this.isPrivateSession = false,
    this.androidAudioSessionId,
  });

  final PlayableTrack? currentTrack;
  final List<PlayableTrack> queue;
  final int currentIndex;
  final String? activeQueueContextId;
  final FluteProcessingState processingState;
  final bool isPlaying;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final bool shuffleEnabled;
  final FluteRepeatMode repeatMode;

  /// Active playback speed (`0.75` to `2.0`).
  final double playbackSpeed;

  /// Remaining sleep countdown when a timed sleep timer is active.
  final Duration? sleepTimerRemaining;

  /// True when playback will pause automatically at the end of the current track.
  final bool sleepTimerEndOfTrack;

  final String? errorMessage;

  /// Non-blocking informational notice (e.g. deleted file auto-skipped).
  final String? noticeMessage;

  /// True when playback paused due to a network drop and can be retried from
  /// [position].
  final bool canRetryNetwork;

  /// Seamless crossfade/AutoMix duration in seconds (`0` to `6`).
  final int crossfadeSeconds;

  /// Whether silence skipping is enabled.
  final bool skipSilenceEnabled;

  /// Whether consistent volume normalization is active.
  final bool volumeNormalizationEnabled;

  /// Whether Private/Incognito listening session is active (pauses history &
  /// Wrapped logging).
  final bool isPrivateSession;

  /// Native Android `audioSessionId` exposed for hardware normalization hooks.
  final int? androidAudioSessionId;

  /// Whether any sleep timer mode is active.
  bool get hasSleepTimer => sleepTimerEndOfTrack || sleepTimerRemaining != null;

  /// Returns a copy with selectively updated fields.
  FlutePlaybackSnapshot copyWith({
    PlayableTrack? currentTrack,
    bool clearCurrentTrack = false,
    List<PlayableTrack>? queue,
    int? currentIndex,
    String? activeQueueContextId,
    bool clearActiveQueueContextId = false,
    FluteProcessingState? processingState,
    bool? isPlaying,
    Duration? position,
    Duration? bufferedPosition,
    Duration? duration,
    bool clearDuration = false,
    bool? shuffleEnabled,
    FluteRepeatMode? repeatMode,
    double? playbackSpeed,
    Duration? sleepTimerRemaining,
    bool clearSleepTimerRemaining = false,
    bool? sleepTimerEndOfTrack,
    String? errorMessage,
    bool clearErrorMessage = false,
    String? noticeMessage,
    bool clearNoticeMessage = false,
    bool? canRetryNetwork,
    int? crossfadeSeconds,
    bool? skipSilenceEnabled,
    bool? volumeNormalizationEnabled,
    bool? isPrivateSession,
    int? androidAudioSessionId,
  }) {
    return FlutePlaybackSnapshot(
      currentTrack: clearCurrentTrack
          ? null
          : (currentTrack ?? this.currentTrack),
      queue: queue ?? this.queue,
      currentIndex: currentIndex ?? this.currentIndex,
      activeQueueContextId: clearActiveQueueContextId
          ? null
          : (activeQueueContextId ?? this.activeQueueContextId),
      processingState: processingState ?? this.processingState,
      isPlaying: isPlaying ?? this.isPlaying,
      position: position ?? this.position,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      duration: clearDuration ? null : (duration ?? this.duration),
      shuffleEnabled: shuffleEnabled ?? this.shuffleEnabled,
      repeatMode: repeatMode ?? this.repeatMode,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      sleepTimerRemaining: clearSleepTimerRemaining
          ? null
          : (sleepTimerRemaining ?? this.sleepTimerRemaining),
      sleepTimerEndOfTrack: sleepTimerEndOfTrack ?? this.sleepTimerEndOfTrack,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
      noticeMessage: clearNoticeMessage
          ? null
          : (noticeMessage ?? this.noticeMessage),
      canRetryNetwork: canRetryNetwork ?? this.canRetryNetwork,
      crossfadeSeconds: crossfadeSeconds ?? this.crossfadeSeconds,
      skipSilenceEnabled: skipSilenceEnabled ?? this.skipSilenceEnabled,
      volumeNormalizationEnabled:
          volumeNormalizationEnabled ?? this.volumeNormalizationEnabled,
      isPrivateSession: isPrivateSession ?? this.isPrivateSession,
      androidAudioSessionId:
          androidAudioSessionId ?? this.androidAudioSessionId,
    );
  }
}
