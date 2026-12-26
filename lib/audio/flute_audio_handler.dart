import 'dart:async';
import 'dart:collection';
import 'dart:io' as io;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../cloud_providers/cloud_models.dart';
import '../cloud_providers/cloud_storage_provider.dart';
import '../core/network/network_speed_tracker.dart';
import '../core/services/native_device_features.dart';
import '../online_music/online_music_models.dart';
import '../online_music/verified_track_matcher.dart';
import '../stream_links/stream_link_models.dart';
import 'audio_player_adapter.dart';
import 'playable_track.dart';
import 'playback_snapshot.dart';
import 'queue_manager.dart';
import 'stream_source_resolver.dart';

/// Callback invoked when a track is missing/trashed on the cloud so Drift
/// metadata can be pruned cleanly.
typedef MissingTrackCallback = Future<void> Function(PlayableTrack track);

/// Callback invoked when a track begins streaming so play stats update.
typedef TrackStartedCallback = Future<void> Function(PlayableTrack track);

/// Callback invoked whenever exact-second resume state should persist.
typedef PlaybackPersistCallback = Future<void> Function(
  FlutePlaybackSnapshot snapshot,
);

/// Callback invoked when a meaningful listening slice completes so local
/// Wrapped stats can log duration while honoring Private Session & exclusions.
typedef ListeningSliceCallback = Future<void> Function({
  required PlayableTrack track,
  required Duration listened,
  required bool isPrivateSession,
});

typedef RelatedTracksCallback = Future<List<PlayableTrack>> Function(
  List<PlayableTrack> seeds,
);

typedef _PreviousQueueSnapshot = ({
  List<PlayableTrack> queue,
  int currentIndex,
  Duration position,
  String? queueContextId,
  bool shuffleEnabled,
  FluteRepeatMode repeatMode,
  DateTime capturedAt,
});

typedef _CachedStream = ({
  String trackKey,
  CloudStreamSource source,
  DateTime expiresAt,
});

class _VerifiedFailoverSession {
  _VerifiedFailoverSession(this.trackKey, this.candidates);

  final String trackKey;
  final List<({PlayableTrack track, TrackMatchTier tier})> candidates;
  int nextIndex = 0;
}

/// Supported sleep timer presets for Now Playing.
enum SleepTimerOption {
  off('Off', null),
  min15('15 min', Duration(minutes: 15)),
  min30('30 min', Duration(minutes: 30)),
  min45('45 min', Duration(minutes: 45)),
  min60('60 min', Duration(minutes: 60)),
  endOfTrack('End of Track', null);

  const SleepTimerOption(this.label, this.duration);

  final String label;
  final Duration? duration;
}

/// Background & lock-screen audio handler backed by [AudioPlayerAdapter],
/// [QueueManager], and [StreamSourceResolver].
///
/// Streams 100% online with zero local audio file caching, pre-fetches the
/// next track's authenticated stream URL within 15 seconds of track end,
/// recovers from mid-stream 401/403 OAuth token expirations, prunes & skips
/// missing/deleted cloud files with an infinite-loop guard, supports sleep
/// timers and playback speed, and preserves position for network handoff retries.
class FluteAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  /// Creates an [FluteAudioHandler].
  FluteAudioHandler({
    required this._streamResolver,
    AudioPlayerAdapter? playerAdapter,
    QueueManager? queueManager,
    this._prefetchWindow = const Duration(seconds: 15),
    this._sleepTickDuration = const Duration(seconds: 1),
    this._sleepFadeDuration = const Duration(seconds: 10),
    this._reconnectBackoffDelays = defaultReconnectBackoffDelays,
    this._stallTimeout = const Duration(seconds: 8),
    this.onMissingTrack,
    this.onTrackStarted,
    this.onPersistPlaybackState,
    this.onListeningSlice,
    this.onVolumeNormalizationChanged,
    this.onRelatedTracks,
  }) : _player = playerAdapter ?? JustAudioPlayerAdapter(),
       _queueManager = queueManager ?? QueueManager() {
    _subscriptions.addAll(<StreamSubscription<dynamic>>[
      _player.processingStateStream.listen(_onProcessingStateChanged),
      _player.playingStream.listen(_onPlayingChanged),
      _player.positionStream.listen(_onPositionChanged),
      _player.bufferedPositionStream.listen((_) => _emitState()),
      _player.durationStream.listen(_onDurationChanged),
      _player.errorStream.listen(_onPlayerError),
    ]);
    _emitState();
  }

  /// Supported playback speeds exposed to the Now Playing UI.
  static const List<double> supportedSpeeds = <double>[
    0.85,
    1.0,
    1.15,
    1.25,
    1.5,
    2.0,
  ];

  /// Exponential backoff delays used for silent network auto-reconnect.
  static const List<Duration> defaultReconnectBackoffDelays = <Duration>[
    Duration(milliseconds: 1500),
    Duration(seconds: 3),
    Duration(seconds: 5),
  ];

  final StreamSourceResolver _streamResolver;
  final AudioPlayerAdapter _player;
  final QueueManager _queueManager;
  final Duration _prefetchWindow;
  final Duration _sleepTickDuration;
  final Duration _sleepFadeDuration;
  final List<Duration> _reconnectBackoffDelays;
  final Duration _stallTimeout;

  /// Optional callback invoked to prune deleted/missing tracks from Drift.
  final MissingTrackCallback? onMissingTrack;

  /// Optional callback invoked when a track starts playing.
  final TrackStartedCallback? onTrackStarted;

  /// Optional callback invoked to persist queue + exact position to Drift.
  final PlaybackPersistCallback? onPersistPlaybackState;

  /// Optional callback logging continuous listening slices for local Wrapped.
  final ListeningSliceCallback? onListeningSlice;

  /// Optional platform hook notified when Android volume normalization toggles.
  final Future<void> Function(bool enabled, int? audioSessionId)?
  onVolumeNormalizationChanged;
  final RelatedTracksCallback? onRelatedTracks;

  Future<void> Function()? _stopPreviewCallback;
  bool _userPaused = false;
  bool get isUserPaused => _userPaused;

  /// Registers the app-wide preview player for immediate pause/stop cleanup.
  void setPreviewStopCallback(Future<void> Function()? callback) {
    _stopPreviewCallback = callback;
  }

  Future<void> _stopPreview() async {
    try {
      await _stopPreviewCallback?.call();
    } catch (_) {}
  }

  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];
  static const int _ramAudioBudgetBytes = 12 * 1024 * 1024;
  static const int _upcomingTrackPrebufferBytes = 512 * 1024;
  final StreamController<FlutePlaybackSnapshot> _snapshotController =
      StreamController<FlutePlaybackSnapshot>.broadcast();
  final StreamController<void> _queueReplacedController =
      StreamController<void>.broadcast();
  Future<void> _playerOperationTail = Future<void>.value();

  final Map<String, _CachedStream> _prefetchedSources =
      <String, _CachedStream>{};
  final Map<String, ProgressiveRamAudioSource> _prefetchedRamSources =
      <String, ProgressiveRamAudioSource>{};
  final Set<String> _inflightPrefetches = <String>{};
  final Set<String> _queuedPrefetchKeys = <String>{};
  final Set<String> _streamsRequiringRefresh = <String>{};
  final Queue<
    ({PlayableTrack track, bool generationIndependent, bool prebufferAudio})
  >
  _pendingPrefetches =
      Queue<
        ({PlayableTrack track, bool generationIndependent, bool prebufferAudio})
      >();
  final Set<String> _failedKeysInSkipChain = <String>{};
  Timer? _prefetchResumeTimer;
  DateTime? _lastTrackInteractionAt;
  int _interactionGeneration = 0;
  int _cacheRevision = 0;

  FlutePlaybackSnapshot _snapshot = const FlutePlaybackSnapshot();
  _PreviousQueueSnapshot? _previousQueueSnapshot;
  String? _activeQueueContextId;
  bool _isUserSelectedTrack = false;
  Duration _lastKnownPosition = Duration.zero;
  int _loadGeneration = 0;
  int _handledCompletionGeneration = -1;
  int _onlineStepRetryCount = 0;
  int _reconnectAttemptCount = 0;
  String? _loadedPlaybackKey;
  static const int _playCountThresholdMs = 5000;
  static const int _maxListenDeltaMs = 1500;

  bool _loadedFromCache = false;
  bool _streamRefreshAttempted = false;
  bool _hasStartedCurrentTrack = false;
  String? _playCountSessionTrackKey;
  int _accumulatedActiveListenMs = 0;
  Duration? _lastListenTrackPosition;
  int? _failoverInProgressGeneration;
  _VerifiedFailoverSession? _failoverSession;
  ProgressiveRamAudioSource? _activeRamAudioSource;
  bool _wantPlaying = false;
  bool? _optimisticPlaying;
  DateTime? _optimisticPlayingUntil;
  int _playPauseRevision = 0;
  bool _canRetryNetwork = false;
  double _playbackSpeed = 1.0;
  int _crossfadeSeconds = 0;
  bool _skipSilenceEnabled = false;
  bool _volumeNormalizationEnabled = false;
  bool _isPrivateSession = false;
  bool _crossfadeAdvanceInProgress = false;
  DateTime? _listeningSegmentStartedAt;
  PlayableTrack? _listeningSegmentTrack;
  DateTime? _lastPersistedAt;
  DateTime? _lastAudioServiceStateAt;
  String? _lastAudioServiceSignature;
  Timer? _sleepTimer;
  Timer? _reconnectTimer;
  Timer? _stallWatchdogTimer;
  Duration? _stallWatchdogPosition;
  Duration? _sleepTimerRemaining;
  bool _sleepTimerEndOfTrack = false;
  String? _errorMessage;
  String? _noticeMessage;

  /// Latest synchronous playback snapshot.
  FlutePlaybackSnapshot get currentSnapshot => _snapshot;

  /// Broadcast stream of playback and queue snapshots for Riverpod/UI consumers.
  Stream<FlutePlaybackSnapshot> get snapshotStream =>
      _snapshotController.stream;

  /// Emits once when a user-selected queue replaces another active queue.
  Stream<void> get queueReplacedStream => _queueReplacedController.stream;

  /// Clears the currently displayed informational [noticeMessage].
  void clearNotice() {
    if (_noticeMessage == null) {
      return;
    }
    _noticeMessage = null;
    _emitState();
  }

  /// Sets playback speed (for example `0.75`, `1.0`, `1.25`, `1.5`, `2.0`).
  Future<void> setPlaybackSpeed(double speed) async {
    final double clamped = speed.clamp(0.5, 2.5);
    _playbackSpeed = clamped;
    await _player.setSpeed(clamped);
    _emitState();
  }

  /// Configures seamless Crossfade / AutoMix (`0` = Gapless Off, `1..6` seconds).
  void setCrossfadeSeconds(int seconds) {
    _crossfadeSeconds = seconds.clamp(0, 6);
    _emitState();
  }

  /// Enables artist/album spacing and track freshness weighting for shuffle.
  void setSmartShuffleEnabled(bool enabled) {
    _queueManager.setSmartShuffleEnabled(enabled);
    _emitState();
  }

  /// Enables or disables automatic silence skipping where supported.
  Future<void> setSkipSilenceEnabled(bool enabled) async {
    _skipSilenceEnabled = enabled;
    final AudioPlayerAdapter adapter = _player;
    if (adapter is AdvancedAudioPlayerAdapter) {
      try {
        await adapter.setSkipSilenceEnabled(enabled);
      } catch (_) {}
    }
    _emitState();
  }

  /// Enables Android's gentle native loudness effect when the player supports it.
  Future<void> setVolumeLevelingEnabled(bool enabled) async {
    final AudioPlayerAdapter adapter = _player;
    if (adapter is VolumeLevelingAudioPlayerAdapter) {
      try {
        await adapter.setVolumeLevelingEnabled(enabled);
      } catch (_) {
        // Keep playback available on unsupported Android devices and test hosts.
      }
    }
  }

  /// Enables or disables consistent volume normalization across tracks.
  Future<void> setVolumeNormalizationEnabled(bool enabled) async {
    _volumeNormalizationEnabled = enabled;
    final AudioPlayerAdapter adapter = _player;
    final int? sessionId = adapter is AdvancedAudioPlayerAdapter
        ? adapter.androidAudioSessionId
        : null;
    try {
      await onVolumeNormalizationChanged?.call(enabled, sessionId);
    } catch (_) {}
    _emitState();
  }

  /// Toggles Private / Incognito listening session (pauses play history & Wrapped).
  void setPrivateSession(bool enabled) {
    if (_isPrivateSession == enabled) {
      return;
    }
    _flushListeningSlice();
    _isPrivateSession = enabled;
    _noticeMessage = enabled
        ? 'Private Session active — listening history paused'
        : 'Private Session ended';
    _emitState();
  }

  /// Extends an active sleep timer by [delta] (for Shake-to-Extend Sleep Timer),
  /// returning `true` when an active sleep timer was extended.
  bool extendSleepTimerBy(Duration delta) {
    if (delta <= Duration.zero) {
      return false;
    }
    if (_sleepTimerRemaining == null && !_sleepTimerEndOfTrack) {
      return false;
    }
    final Duration nextTotal =
        (_sleepTimerRemaining ?? const Duration(minutes: 5)) + delta;
    setSleepTimer(SleepTimerOption.min15, customDuration: nextTotal);
    _noticeMessage = 'Sleep Timer extended +${delta.inMinutes} min';
    _emitState();
    return true;
  }

  /// Sets temporary volume attenuation (e.g. ducking to `0.2` during preview).
  Future<void> setDuckingVolume(double volume) => _player.setVolume(volume);

  /// Replaces upcoming tracks after the currently playing song with deduplicated
  /// [radioTracks] without interrupting playback.
  Future<void> startRadioQueue(List<PlayableTrack> radioTracks) async {
    final PlayableTrack? current = _queueManager.currentTrack;
    if (current == null || radioTracks.isEmpty) {
      return;
    }
    _activeQueueContextId = null;
    final String currentKey = _trackKey(current);
    final Set<String> seenKeys = <String>{currentKey};
    // Remove all tracks after currentIndex cleanly, then append unique radio tracks.
    for (
      int i = _queueManager.length - 1;
      i > _queueManager.currentIndex;
      i--
    ) {
      _queueManager.removeAt(i);
    }
    for (final PlayableTrack candidate in radioTracks) {
      final String key = _trackKey(candidate);
      if (seenKeys.add(key)) {
        _queueManager.addToQueue(candidate);
      }
    }
    _prefetchedSources.clear();
    _syncAudioServiceQueue();
    _emitState();
    _prefetchNextOnlineTrackIfApplicable();
  }

  /// Restores saved queue, track index, and exact second silently (paused,
  /// ready for 1-tap Continue Listening without blaring audio on launch).
  Future<void> restoreSavedState({
    required List<PlayableTrack> queue,
    required int currentIndex,
    required Duration position,
    bool shuffleEnabled = false,
    FluteRepeatMode repeatMode = FluteRepeatMode.off,
  }) async {
    if (queue.isEmpty || _queueManager.isEmpty == false) {
      return;
    }
    final PlayableTrack? restored = _queueManager.restoreQueueState(
      tracks: queue,
      currentIndex: currentIndex,
      shuffleEnabled: shuffleEnabled,
      repeatMode: repeatMode,
    );
    if (restored == null) {
      return;
    }
    _lastKnownPosition = position < Duration.zero ? Duration.zero : position;
    _wantPlaying = false;
    _syncAudioServiceQueue();
    _emitState();
  }

  /// Replaces the active queue with a previously saved independent queue
  /// [queue] at [currentIndex] and [position], optionally resuming playback.
  Future<void> switchToQueueSnapshot({
    required List<PlayableTrack> queue,
    required int currentIndex,
    required Duration position,
    bool shuffleEnabled = false,
    FluteRepeatMode repeatMode = FluteRepeatMode.off,
    bool autoPlay = true,
    String? queueContextId,
  }) async {
    final PlayableTrack? restored = _queueManager.restoreQueueState(
      tracks: queue,
      currentIndex: currentIndex,
      shuffleEnabled: shuffleEnabled,
      repeatMode: repeatMode,
    );
    if (restored == null) {
      return;
    }
    _activeQueueContextId = queueContextId;
    _isUserSelectedTrack = true;
    _prefetchedSources.clear();
    _syncAudioServiceQueue();
    await _loadAndPlayCurrentTrack(
      initialPosition: position < Duration.zero ? Duration.zero : position,
      autoPlay: autoPlay,
      resetSkipChain: true,
    );
  }

  /// Configures or cancels the Now Playing sleep timer, fading volume smoothly
  /// over the final 5 seconds before pausing and restoring volume to `1.0`.
  void setSleepTimer(SleepTimerOption option, {Duration? customDuration}) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerEndOfTrack = false;
    _sleepTimerRemaining = null;
    unawaited(_player.setVolume(1.0));

    if (option == SleepTimerOption.off) {
      _emitState();
      return;
    }

    if (option == SleepTimerOption.endOfTrack) {
      _sleepTimerEndOfTrack = true;
      _emitState();
      return;
    }

    final Duration? total = customDuration ?? option.duration;
    if (total == null || total <= Duration.zero) {
      _emitState();
      return;
    }

    _sleepTimerRemaining = total;
    _sleepTimer = Timer.periodic(_sleepTickDuration, (Timer timer) {
      final Duration? current = _sleepTimerRemaining;
      if (current == null) {
        timer.cancel();
        _sleepTimer = null;
        return;
      }
      final Duration next = current - _sleepTickDuration;
      if (next <= Duration.zero) {
        timer.cancel();
        _sleepTimer = null;
        _sleepTimerRemaining = null;
        unawaited(_finishSleepTimerWithFadeOut());
      } else {
        _sleepTimerRemaining = next;
        if (_sleepFadeDuration > Duration.zero && next <= _sleepFadeDuration) {
          final double volume =
              (next.inMilliseconds / _sleepFadeDuration.inMilliseconds).clamp(
                0.0,
                1.0,
              );
          unawaited(_player.setVolume(volume));
        }
        _emitState();
      }
    });
    _emitState();
  }

  Future<void> _finishSleepTimerWithFadeOut() async {
    await _player.setVolume(0.0);
    await pause();
    await _player.setVolume(1.0);
  }

  /// Updates track title in the active queue when a song is renamed.
  void updateTrackTitle(int trackId, String newTitle) {
    PlayableTrack? target;
    for (final PlayableTrack track in _queueManager.tracks) {
      if (track.trackId == trackId) {
        target = track;
        break;
      }
    }
    if (target == null) {
      return;
    }
    final PlayableTrack updated = PlayableTrack(
      trackId: target.trackId,
      cloudType: target.cloudType,
      remoteFileId: target.remoteFileId,
      title: newTitle,
      artist: target.artist,
      album: target.album,
      durationMs: target.durationMs,
      mimeType: target.mimeType,
      sourceType: target.sourceType,
      sourceUrl: target.sourceUrl,
      artworkUrl: target.artworkUrl,
    );
    _queueManager.updateTrackMetadata(updated);
    _syncAudioServiceQueue();
    _emitState();
  }

  /// Removes tracks that were deleted from cloud storage while active/queued.
  Future<void> removeDeletedTracks(Set<String> remoteFileIds) async {
    if (remoteFileIds.isEmpty || _queueManager.isEmpty) {
      return;
    }

    final PlayableTrack? previousCurrent = _queueManager.currentTrack;
    final bool deletedCurrent =
        previousCurrent != null &&
        remoteFileIds.contains(previousCurrent.remoteFileId);

    for (int i = _queueManager.length - 1; i >= 0; i--) {
      final PlayableTrack item = _queueManager.tracks[i];
      if (remoteFileIds.contains(item.remoteFileId)) {
        _activeQueueContextId = null;
        _queueManager.removeAt(i);
      }
    }
    _prefetchedSources.clear();
    _syncAudioServiceQueue();

    if (_queueManager.isEmpty) {
      await stop();
      return;
    }

    if (deletedCurrent) {
      await _loadAndPlayCurrentTrack(
        autoPlay: _wantPlaying || _player.playing,
        resetSkipChain: true,
      );
    } else {
      _emitState();
    }
  }

  /// Retries playback from the last known position after a network drop.
  Future<void> retryPlayback() async {
    _cancelReconnectTimer();
    _reconnectAttemptCount = 0;
    if (_queueManager.currentTrack == null) {
      return;
    }
    _failedKeysInSkipChain.clear();
    _canRetryNetwork = false;
    _errorMessage = null;
    await _loadAndPlayCurrentTrack(
      initialPosition: _lastKnownPosition,
      forceFreshSource: true,
      autoPlay: true,
      resetSkipChain: true,
    );
  }

  /// Replaces the queue with [tracks] and starts streaming [startIndex] at
  /// optional [initialPosition] (supporting Per-Playlist Smart Resume).
  Future<void> playTracks(
    List<PlayableTrack> tracks, {
    int startIndex = 0,
    int? expectedTrackId,
    Duration initialPosition = Duration.zero,
    bool seedRelatedRadio = true,
    String? queueContextId,
    bool isUserSelectedTrack = false,
  }) async {
    if (startIndex < 0 ||
        startIndex >= tracks.length ||
        (expectedTrackId != null &&
            tracks[startIndex].trackId != expectedTrackId)) {
      if (tracks.isEmpty) {
        await stop();
        return;
      }
      final int generation = _loadGeneration + 1;
      debugPrint(
        'Playback rejected: selected track does not match queue index.',
      );
      await stop();
      if (generation != _loadGeneration) return;
      _errorMessage =
          'The selected track is no longer in this queue. Select it again.';
      _emitState(processingOverride: FluteProcessingState.error);
      return;
    }
    if (isUserSelectedTrack) {
      _capturePreviousQueueIfDifferent(tracks);
    }
    _activeQueueContextId = queueContextId;
    _isUserSelectedTrack = isUserSelectedTrack;
    _failedKeysInSkipChain.clear();
    final PlayableTrack? selected = _queueManager.playNow(
      tracks,
      startIndex: startIndex,
    );
    _syncAudioServiceQueue();
    if (selected == null) {
      await stop();
      return;
    }
    await _loadAndPlayCurrentTrack(
      initialPosition: initialPosition > Duration.zero
          ? initialPosition
          : Duration.zero,
      resetSkipChain: true,
    );
    if (tracks.length == 1 && seedRelatedRadio) {
      unawaited(_appendRelatedTracks(<PlayableTrack>[selected]));
    }
  }

  void _capturePreviousQueueIfDifferent(List<PlayableTrack> nextQueue) {
    final List<PlayableTrack> activeQueue = _queueManager.tracks;
    if (activeQueue.length < 2 || nextQueue.isEmpty) return;
    final bool sameQueue =
        activeQueue.length == nextQueue.length &&
        List<bool>.generate(
          activeQueue.length,
          (int index) =>
              _trackKey(activeQueue[index]) == _trackKey(nextQueue[index]),
        ).every((bool same) => same);
    if (sameQueue) return;

    _previousQueueSnapshot = (
      queue: List<PlayableTrack>.unmodifiable(activeQueue),
      currentIndex: _queueManager.currentIndex,
      position: _canRetryNetwork ? _lastKnownPosition : _player.position,
      queueContextId: _activeQueueContextId,
      shuffleEnabled: _queueManager.shuffleEnabled,
      repeatMode: _queueManager.repeatMode,
      capturedAt: DateTime.now(),
    );
    if (!_queueReplacedController.isClosed) {
      _queueReplacedController.add(null);
    }
  }

  /// Restores the queue displaced by the latest user-selected replacement.
  /// Undo is available for five seconds and cannot recursively replace itself.
  Future<bool> restorePreviousQueue() async {
    final _PreviousQueueSnapshot? previous = _previousQueueSnapshot;
    if (previous == null ||
        DateTime.now().difference(previous.capturedAt) >
            const Duration(seconds: 5)) {
      _previousQueueSnapshot = null;
      return false;
    }

    final PlayableTrack? restored = _queueManager.restoreQueueState(
      tracks: previous.queue,
      currentIndex: previous.currentIndex,
      shuffleEnabled: previous.shuffleEnabled,
      repeatMode: previous.repeatMode,
    );
    if (restored == null) return false;

    _previousQueueSnapshot = null;
    _activeQueueContextId = previous.queueContextId;
    _isUserSelectedTrack = true;
    _lastKnownPosition = previous.position;
    _prefetchedSources.clear();
    _failedKeysInSkipChain.clear();
    _syncAudioServiceQueue();
    await _loadAndPlayCurrentTrack(
      initialPosition: previous.position,
      autoPlay: true,
      resetSkipChain: true,
    );
    return true;
  }

  /// Inserts [track] immediately after the current track.
  Future<void> enqueueNext(PlayableTrack track) async {
    _activeQueueContextId = null;
    final bool wasEmpty = _queueManager.isEmpty;
    if (wasEmpty) _isUserSelectedTrack = true;
    _queueManager.playNext(track);
    _prefetchedSources.clear();
    _syncAudioServiceQueue();
    if (wasEmpty) {
      await _loadAndPlayCurrentTrack(resetSkipChain: true);
    } else {
      _emitState();
    }
  }

  /// Appends [track] to the end of the queue.
  Future<void> enqueueLast(PlayableTrack track) async {
    _activeQueueContextId = null;
    final bool wasEmpty = _queueManager.isEmpty;
    if (wasEmpty) _isUserSelectedTrack = true;
    _queueManager.addToQueue(track);
    _syncAudioServiceQueue();
    if (wasEmpty) {
      await _loadAndPlayCurrentTrack(resetSkipChain: true);
    } else {
      _emitState();
    }
  }

  /// Removes the item at [index] from the queue.
  Future<void> removeFromQueueAt(int index) async {
    _activeQueueContextId = null;
    final bool removedCurrent = index == _queueManager.currentIndex;
    _queueManager.removeAt(index);
    _prefetchedSources.clear();
    _syncAudioServiceQueue();

    if (_queueManager.isEmpty) {
      await stop();
      return;
    }

    if (removedCurrent) {
      await _loadAndPlayCurrentTrack(
        autoPlay: _wantPlaying || _player.playing,
        resetSkipChain: true,
      );
    } else {
      _emitState();
    }
  }

  /// Reorders a queue entry from [oldIndex] to target [newIndex].
  void reorderQueue(int oldIndex, int newIndex) {
    _activeQueueContextId = null;
    _queueManager.reorder(oldIndex, newIndex);
    _prefetchedSources.clear();
    _syncAudioServiceQueue();
    _emitState();
  }

  /// Clears the queue and stops playback.
  Future<void> clearQueue() async {
    _prefetchedSources.clear();
    _failedKeysInSkipChain.clear();
    _queueManager.clear();
    _syncAudioServiceQueue();
    await stop();
  }

  /// Toggles non-destructive Fisher-Yates shuffle.
  Future<void> toggleShuffle() async {
    final bool enabled = _queueManager.toggleShuffle();
    await setShuffleMode(
      enabled ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
    );
  }

  /// Cycles repeat mode (`off` -> `all` -> `one` -> `off`).
  Future<void> cycleRepeatMode() async {
    final FluteRepeatMode next = _queueManager.cycleRepeatMode();
    await setRepeatMode(_toAudioServiceRepeatMode(next));
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    if (parentMediaId == 'root') {
      return const <MediaItem>[
        MediaItem(id: 'favorites', title: 'Favorites', playable: false),
        MediaItem(id: 'playlists', title: 'Playlists', playable: false),
      ];
    }
    if (parentMediaId == 'favorites' || parentMediaId == 'playlists') {
      return queue.value;
    }
    return const <MediaItem>[];
  }

  void _setOptimisticPlaying(bool? value) {
    _optimisticPlaying = value;
    _optimisticPlayingUntil = value == null
        ? null
        : DateTime.now().add(const Duration(milliseconds: 500));
  }

  @override
  Future<void> play() async {
    final PlayableTrack? track = _queueManager.currentTrack;
    if (track == null) {
      return;
    }
    final int playPauseRev = ++_playPauseRevision;
    _wantPlaying = true;
    _userPaused = false;
    _errorMessage = null;
    _canRetryNetwork = false;
    _setOptimisticPlaying(true);
    _emitState();
    final int generation = _loadGeneration;
    unawaited(_player.setVolume(1.0).catchError((Object _) {}));
    if (playPauseRev != _playPauseRevision ||
        generation != _loadGeneration ||
        _queueManager.currentTrack?.playbackKey != track.playbackKey) {
      return;
    }
    if (_loadedPlaybackKey != _trackKey(track) ||
        _player.processingState == FluteProcessingState.idle ||
        _player.processingState == FluteProcessingState.error) {
      await _loadAndPlayCurrentTrack(
        initialPosition: _lastKnownPosition,
        resetSkipChain: true,
      );
      return;
    }
    if (_player.processingState == FluteProcessingState.completed) {
      _resetPlayCountSession(
        trackKey: _trackKey(track),
        baselinePosition: Duration.zero,
      );
      await _player.seek(Duration.zero);
    }
    if (playPauseRev != _playPauseRevision ||
        generation != _loadGeneration ||
        _loadedPlaybackKey != track.playbackKey) {
      return;
    }
    try {
      await _serializePlayerOperation<void>(() async {
        if (playPauseRev != _playPauseRevision ||
            generation != _loadGeneration ||
            _loadedPlaybackKey != track.playbackKey) {
          return;
        }
        await _player.play();
      });
    } catch (_) {
      if (playPauseRev == _playPauseRevision) {
        _setOptimisticPlaying(null);
        _wantPlaying = _player.playing;
        _emitState();
      }
      rethrow;
    }
    if (playPauseRev == _playPauseRevision) {
      _emitState();
    }
  }

  @override
  Future<void> pause() async {
    final int playPauseRev = ++_playPauseRevision;
    final int generation = ++_loadGeneration;
    _userPaused = true;
    await _pausePlayerNow(
      generation,
      playPauseRev: playPauseRev,
      propagateError: true,
    );
  }

  /// Pauses for a route/focus interruption while preserving the user's intent.
  Future<void> pauseForInterruption() async {
    final int playPauseRev = ++_playPauseRevision;
    final int generation = ++_loadGeneration;
    await _pausePlayerNow(
      generation,
      playPauseRev: playPauseRev,
      propagateError: false,
    );
  }

  Future<void> _pausePlayerNow(
    int generation, {
    int? playPauseRev,
    bool propagateError = false,
  }) async {
    _wantPlaying = false;
    _setOptimisticPlaying(false);
    _cancelStallWatchdog();
    _cancelReconnectTimer();
    _emitState();
    unawaited(_stopPreview().catchError((Object _) {}));
    try {
      await _serializePlayerOperation<void>(() async {
        if (generation != _loadGeneration ||
            (playPauseRev != null && playPauseRev != _playPauseRevision)) {
          return;
        }
        await _player.pause();
      });
    } catch (_) {
      if (propagateError &&
          (playPauseRev == null || playPauseRev == _playPauseRevision)) {
        _setOptimisticPlaying(null);
        _wantPlaying = _player.playing;
        _emitState();
        rethrow;
      }
    } finally {
      if (generation == _loadGeneration) {
        unawaited(_player.setVolume(1.0).catchError((Object _) {}));
      }
    }
    if (generation != _loadGeneration ||
        (playPauseRev != null && playPauseRev != _playPauseRevision)) {
      return;
    }
    _emitState();
    _persistNow();
  }

  @override
  Future<void> stop() async {
    final int playPauseRev = ++_playPauseRevision;
    final int generation = ++_loadGeneration;
    _markTrackInteraction();
    _wantPlaying = false;
    _setOptimisticPlaying(null);
    _loadedPlaybackKey = null;
    _activeQueueContextId = null;
    _isUserSelectedTrack = false;
    _userPaused = true;
    _crossfadeAdvanceInProgress = false;
    _failoverSession = null;
    _canRetryNetwork = false;
    _errorMessage = null;
    _noticeMessage = null;
    _lastKnownPosition = Duration.zero;
    _reconnectAttemptCount = 0;
    _onlineStepRetryCount = 0;
    _flushListeningSlice();
    _resetPlayCountSession();
    _cancelStallWatchdog();
    _cancelReconnectTimer();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerRemaining = null;
    _sleepTimerEndOfTrack = false;
    _clearRamAudioSource();
    _clearPrefetchedRamSources();
    unawaited(_stopPreview().catchError((Object _) {}));

    // Stop the adapter immediately instead of queueing behind a blocked
    // in-flight load inside _serializePlayerOperation.
    unawaited(_player.pause().catchError((Object _) {}));
    try {
      await _player.stop().timeout(const Duration(milliseconds: 250));
    } catch (_) {}
    try {
      await _player.setVolume(1.0).timeout(const Duration(milliseconds: 100));
    } catch (_) {}
    if (generation == _loadGeneration && playPauseRev == _playPauseRevision) {
      _emitState(
        processingOverride: FluteProcessingState.idle,
        forceStopped: true,
      );
    }
    try {
      await super.stop();
    } catch (_) {}
  }

  @override
  Future<void> seek(Duration position) async {
    final int generation = _loadGeneration;
    _lastKnownPosition = position;
    _lastListenTrackPosition = position;
    await _serializePlayerOperation<void>(() async {
      if (generation != _loadGeneration) return;
      await _player.seek(position);
    });
    if (generation != _loadGeneration) return;
    _emitState();
    _persistNow();
  }

  @override
  Future<void> skipToNext() async {
    final PlayableTrack? next = _queueManager.moveToNext(isAutoAdvance: false);
    if (next == null) {
      await pause();
      return;
    }
    _isUserSelectedTrack = true;
    await _loadAndPlayCurrentTrack(resetSkipChain: true);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_player.position > const Duration(seconds: 3)) {
      await seek(Duration.zero);
      return;
    }
    final PlayableTrack? prev = _queueManager.moveToPrevious();
    if (prev == null) {
      return;
    }
    _isUserSelectedTrack = true;
    await _loadAndPlayCurrentTrack(resetSkipChain: true);
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    final PlayableTrack? selected = _queueManager.jumpTo(index);
    if (selected == null) {
      return;
    }
    _isUserSelectedTrack = true;
    await _loadAndPlayCurrentTrack(resetSkipChain: true);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    _queueManager.setRepeatMode(_fromAudioServiceRepeatMode(repeatMode));
    _prefetchedSources.clear();
    _emitState();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final bool enabled = shuffleMode != AudioServiceShuffleMode.none;
    _queueManager.setShuffleEnabled(enabled);
    _prefetchedSources.clear();
    _syncAudioServiceQueue();
    _emitState();
  }

  @override
  Future<void> onTaskRemoved() async {
    _persistNow();
    await stop();
    unawaited(
      NativeDeviceFeatures.instance
          .hideFloatingIsland()
          .catchError((Object _) {}),
    );
    try {
      await super.onTaskRemoved();
    } catch (_) {}
  }

  /// Releases player resources, timers, and stream subscriptions.
  Future<void> dispose() async {
    _persistNow();
    await _stopPreview();
    _flushListeningSlice();
    _clearRamAudioSource();
    _clearPrefetchedRamSources();
    _prefetchResumeTimer?.cancel();
    _pendingPrefetches.clear();
    _queuedPrefetchKeys.clear();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _cancelReconnectTimer();
    _cancelStallWatchdog();
    for (final StreamSubscription<dynamic> sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    await _player.dispose();
    await _snapshotController.close();
    await _queueReplacedController.close();
  }

  void _clearRamAudioSource() {
    _activeRamAudioSource?.dispose();
    _activeRamAudioSource = null;
  }

  void _clearPrefetchedRamSources({String? preserveKey}) {
    final List<String> keysToClear = _prefetchedRamSources.keys
        .where((String key) => key != preserveKey)
        .toList(growable: false);
    for (final String key in keysToClear) {
      _prefetchedRamSources.remove(key)?.dispose();
    }
  }

  Future<T> _serializePlayerOperation<T>(Future<T> Function() operation) {
    final Completer<T> result = Completer<T>();
    final Future<void> previous = _playerOperationTail;
    _playerOperationTail = () async {
      try {
        await previous;
      } catch (_) {
        // A failed operation must not poison later stop/source requests.
      }
      try {
        result.complete(await operation());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    }();
    return result.future;
  }

  Future<void> _stopIfLoadIsCurrent(int generation) async {
    if (generation != _loadGeneration) return;
    _loadedPlaybackKey = null;
    _clearRamAudioSource();
    _clearPrefetchedRamSources();
    await _serializePlayerOperation<void>(_player.stop);
    if (generation != _loadGeneration) return;
  }

  Future<void> _loadAndPlayCurrentTrack({
    Duration initialPosition = Duration.zero,
    bool forceFreshSource = false,
    bool autoPlay = true,
    bool isAuthRetry = false,
    bool isReconnectAttempt = false,
    int onlineRetryStep = 0,
    bool resetSkipChain = false,
  }) async {
    final PlayableTrack? track = _queueManager.currentTrack;
    if (track == null) {
      return;
    }

    _cancelReconnectTimer();
    if (resetSkipChain) {
      _failedKeysInSkipChain.clear();
    }

    final int generation = ++_loadGeneration;
    final String trackKey = _trackKey(track);
    bool isCurrent() =>
        generation == _loadGeneration &&
        _queueManager.currentTrack?.playbackKey == trackKey;
    _loadedPlaybackKey = null;
    _markTrackInteraction();
    // Silence and release the old stream before even resolving the new source.
    // This also cancels any active RAM warm-up through dispose().
    _clearRamAudioSource();
    _clearPrefetchedRamSources(preserveKey: _trackKey(track));
    await _serializePlayerOperation<void>(_player.stop);
    if (!isCurrent()) return;

    if (!isAuthRetry) {
      _flushListeningSlice();
      _crossfadeAdvanceInProgress = false;
      _streamRefreshAttempted = false;
      _resetPlayCountSession(trackKey: trackKey);
      _failoverSession = null;
      _onlineStepRetryCount = 0;
      if (!isReconnectAttempt) {
        _reconnectAttemptCount = 0;
      }
      _lastKnownPosition = initialPosition;
      _queueManager.recordPlayedForShuffle(track);
    }
    _errorMessage = null;
    _canRetryNetwork = false;
    if (autoPlay) _userPaused = false;
    _wantPlaying = autoPlay && !_userPaused;

    final PlayableTrack streamTrack = track;
    mediaItem.add(_toMediaItem(track));
    _emitState(processingOverride: FluteProcessingState.loading);

    bool fromCache = false;
    try {
      final ({CloudStreamSource source, bool fromCache}) resolution =
          await _resolveOrConsumePrefetch(
            streamTrack,
            forceFresh: forceFreshSource,
            retryStep: onlineRetryStep,
          );
      final CloudStreamSource source = resolution.source;
      fromCache = resolution.fromCache;
      if (!isCurrent() || _userPaused) {
        return;
      }

      if (_isOnlineTrack(streamTrack) &&
          StreamSourceValidator.isPreviewStreamUri(source.streamUri)) {
        throw const OnlineMusicException(
          'Rejected 30-second preview stream URL.',
          code: 'preview_clip_rejected',
        );
      }

      final ProgressiveRamAudioSource? preparedRamSource = _prefetchedRamSources
          .remove(_trackKey(streamTrack));
      final Stream<List<int>> Function(int start, int end)? byteStreamFactory =
          source.contentLength == null ? null : source.byteStreamFactory;
      if (preparedRamSource != null && preparedRamSource.bufferedBytes > 0) {
        preparedRamSource.expandActiveBuffer(
          _ramAudioBudgetBytes - _upcomingTrackPrebufferBytes,
        );
        _activeRamAudioSource = preparedRamSource;
      } else if (byteStreamFactory != null &&
          source.streamUri.scheme != 'https' &&
          source.streamUri.scheme != 'http') {
        preparedRamSource?.dispose();
        final ProgressiveRamAudioSource ramSource = ProgressiveRamAudioSource(
          byteStreamFactory: byteStreamFactory,
          contentLength: source.contentLength,
          maxBytes: _ramAudioBudgetBytes - _upcomingTrackPrebufferBytes,
        );
        _activeRamAudioSource = ramSource;
      } else {
        preparedRamSource?.dispose();
        _clearRamAudioSource();
      }
      final ProgressiveRamAudioSource? ramSource = _activeRamAudioSource;
      final Stream<List<int>> Function(int start, int end)? playerByteStream =
          _activeRamAudioSource?.read;
      final Duration? resolvedDuration =
          await _serializePlayerOperation<Duration?>(() {
            if (!isCurrent()) {
              return Future<Duration?>.value(null);
            }
            return _player.setAuthenticatedSource(
              source.streamUri,
              source.headers,
              tag: _toMediaItem(track),
              initialPosition: initialPosition > Duration.zero
                  ? initialPosition
                  : null,
              byteStreamFactory: playerByteStream,
              contentLength: source.contentLength,
              contentType: source.contentType,
            );
          });
      if (!isCurrent()) {
        return;
      }
      _loadedPlaybackKey = trackKey;
      _loadedFromCache = fromCache;
      if (ramSource != null && playerByteStream != null) {
        unawaited(ramSource.prefetch());
      }

      // Block <30s preview clips from playing as full tracks unless track itself
      // is legitimately shorter than 45s.
      if (track.sourceType == TrackSourceTypes.online &&
          resolvedDuration != null &&
          resolvedDuration < const Duration(seconds: 30) &&
          (track.durationMs == null || track.durationMs! >= 45000)) {
        throw const OnlineMusicException(
          'Rejected short preview stream.',
          code: 'preview_clip_rejected',
        );
      }
      _streamsRequiringRefresh.remove(trackKey);

      _failedKeysInSkipChain.clear();
      _reconnectAttemptCount = 0;

      if (_playbackSpeed != 1.0) {
        await _serializePlayerOperation<void>(() async {
          if (generation != _loadGeneration) return;
          await _player.setSpeed(_playbackSpeed);
        });
        if (generation != _loadGeneration) return;
      }

      if (resolvedDuration != null) {
        mediaItem.add(_toMediaItem(track, durationOverride: resolvedDuration));
      }

      if (autoPlay && !_userPaused) {
        _listeningSegmentTrack = track;
        _listeningSegmentStartedAt = DateTime.now();
        _ensureListenBaseline(track, fallback: _lastKnownPosition);
        await _serializePlayerOperation<void>(() async {
          if (!isCurrent() || _userPaused || _loadedPlaybackKey != trackKey) {
            return;
          }
          await _player.play();
        });
        if (generation != _loadGeneration) return;
      }
      _emitState();
      _persistNow();
      _prefetchNextOnlineTrackIfApplicable();
    } on AudioPlayerError catch (error) {
      if (generation != _loadGeneration) {
        return;
      }
      if (await _retryFailedStream(
        track,
        error,
        generation: generation,
        fromCache: fromCache,
        autoPlay: autoPlay,
      )) {
        return;
      }
      if (!isCurrent()) return;
      if (await _tryVerifiedFailover(track, generation, autoPlay: autoPlay)) {
        return;
      }
      if (!isCurrent()) return;
      if (!track.isStreamLink && error.isMissingFileError) {
        await _handleMissingTrack(track);
        if (generation != _loadGeneration) return;
        return;
      }
      if (error.failureKind == PlaybackFailureKind.network) {
        await _handleNetworkInterruption('Connection interrupted. Tap Retry.');
        if (generation != _loadGeneration) return;
        return;
      }
      if (generation != _loadGeneration) return;
      if (_shouldSkipUnavailableOnlineTrack(track)) {
        await _skipUnavailableTrackWithoutPruning(track);
        if (generation != _loadGeneration) return;
        return;
      }
      await _stopIfLoadIsCurrent(generation);
      if (generation != _loadGeneration) return;
      await _emitTerminalPlaybackError(
        _messageForAudioFailure(error),
        generation: generation,
        displayMessage: true,
      );
    } on OnlineMusicException catch (error) {
      if (generation != _loadGeneration) {
        return;
      }
      _evictStream(track);
      if (await _retryPrimaryResolution(
        track,
        generation,
        autoPlay: autoPlay,
      )) {
        return;
      }
      if (!isCurrent()) return;
      if (await _tryVerifiedFailover(track, generation, autoPlay: autoPlay)) {
        return;
      }
      if (!isCurrent()) return;
      if (error.code == 'preview_clip_rejected' &&
          fromCache &&
          !_streamRefreshAttempted) {
        if (await _retryFailedStream(
          track,
          const AudioPlayerError(message: 'Stream preview rejected'),
          generation: generation,
          fromCache: true,
          autoPlay: autoPlay,
        )) {
          return;
        }
      }
      if (error.isNetworkError) {
        await _handleNetworkInterruption('Connection interrupted. Tap Retry.');
        if (generation != _loadGeneration) return;
        return;
      }
      if (error.code == 'catalog_requires_selection') {
        debugPrint(
          'Playback rejected: catalog entry requires a playable selection.',
        );
        await _stopIfLoadIsCurrent(generation);
        if (!isCurrent()) return;
        _wantPlaying = false;
        _errorMessage = error.message;
        _emitState(processingOverride: FluteProcessingState.error);
        return;
      }
      if (!_streamRefreshAttempted &&
          !_isUnavailableResolution(error) &&
          error.code != 'online_fallbacks_exhausted' &&
          error.code != 'all_stream_sources_failed' &&
          error.code != 'youtube_negative_cache' &&
          _onlineStepRetryCount < 3) {
        _onlineStepRetryCount += 1;
        _prefetchedSources.clear();
        await _loadAndPlayCurrentTrack(
          initialPosition: _lastKnownPosition,
          forceFreshSource: true,
          autoPlay: autoPlay,
          isAuthRetry: true,
          onlineRetryStep: _onlineStepRetryCount,
        );
        if (generation != _loadGeneration) return;
        return;
      }
      if (generation != _loadGeneration) return;
      if (_shouldSkipUnavailableOnlineTrack(track)) {
        await _skipUnavailableTrackWithoutPruning(track);
        if (generation != _loadGeneration) return;
        return;
      }
      await _stopIfLoadIsCurrent(generation);
      if (generation != _loadGeneration) return;
      debugPrint(
        'Stream resolution failed for track ${track.trackId}: '
        '${_isUnavailableResolution(error) ? 'unavailable or restricted' : 'source'}.',
      );
      await _emitTerminalPlaybackError(
        _isUnavailableResolution(error)
            ? _unavailableMessage
            : 'The stream could not be resolved. Tap Retry.',
        generation: generation,
        displayMessage: true,
      );
    } on StreamLinkException catch (error) {
      if (generation != _loadGeneration) {
        return;
      }
      if (await _retryPrimaryResolution(
        track,
        generation,
        autoPlay: autoPlay,
      )) {
        return;
      }
      if (!isCurrent()) return;
      if (await _tryVerifiedFailover(track, generation, autoPlay: autoPlay)) {
        return;
      }
      if (!isCurrent()) return;
      if (error.isUnavailable) {
        await _handleMissingTrack(track);
        if (generation != _loadGeneration) return;
        return;
      }
      if (_isNetworkException(error)) {
        await _handleNetworkInterruption(error.message);
        if (generation != _loadGeneration) return;
        return;
      }
      await _stopIfLoadIsCurrent(generation);
      if (generation != _loadGeneration) return;
      _wantPlaying = false;
      _errorMessage = error.message;
      _emitState(processingOverride: FluteProcessingState.error);
    } on CloudStorageException catch (error) {
      if (generation != _loadGeneration) {
        return;
      }
      if (_isMissingCloudException(error)) {
        await _handleMissingTrack(track);
        if (generation != _loadGeneration) return;
        return;
      }
      if (_isNetworkException(error)) {
        await _handleNetworkInterruption(error.message);
        if (generation != _loadGeneration) return;
        return;
      }
      await _stopIfLoadIsCurrent(generation);
      if (generation != _loadGeneration) return;
      _wantPlaying = false;
      _errorMessage = error.message;
      _emitState(processingOverride: FluteProcessingState.error);
    } catch (error) {
      if (generation != _loadGeneration) {
        return;
      }
      _evictStream(track);
      if (await _retryPrimaryResolution(
        track,
        generation,
        autoPlay: autoPlay,
      )) {
        return;
      }
      if (!isCurrent()) return;
      if (await _tryVerifiedFailover(track, generation, autoPlay: autoPlay)) {
        return;
      }
      if (!isCurrent()) return;
      if (_isNetworkException(error)) {
        await _handleNetworkInterruption(
          'Connection interrupted. Tap Retry to resume.',
        );
        if (generation != _loadGeneration) return;
        return;
      }
      if (_shouldSkipUnavailableOnlineTrack(track)) {
        await _skipUnavailableTrackWithoutPruning(track);
        if (generation != _loadGeneration) return;
        return;
      }
      await _stopIfLoadIsCurrent(generation);
      if (generation != _loadGeneration) return;
      await _emitTerminalPlaybackError(
        error.toString(),
        generation: generation,
      );
    }
  }

  bool _isOnlineTrack(PlayableTrack track) =>
      track.sourceType == TrackSourceTypes.online ||
      track.sourceType == TrackSourceTypes.youtube;

  void _resetPlayCountSession({
    String? trackKey,
    Duration? baselinePosition,
  }) {
    _playCountSessionTrackKey = trackKey;
    _hasStartedCurrentTrack = false;
    _accumulatedActiveListenMs = 0;
    _lastListenTrackPosition = baselinePosition;
  }

  void _ensureListenBaseline(
    PlayableTrack? track, {
    Duration? fallback,
  }) {
    if (track == null) return;
    final String key = _trackKey(track);
    if (_playCountSessionTrackKey != key) {
      _resetPlayCountSession(trackKey: key, baselinePosition: fallback);
    } else {
      _lastListenTrackPosition ??= fallback;
    }
  }

  void _trackActiveListenProgress(Duration position) {
    final PlayableTrack? current = _queueManager.currentTrack;
    if (current == null ||
        _loadedPlaybackKey == null ||
        !_player.playing ||
        _player.processingState != FluteProcessingState.ready) {
      _lastListenTrackPosition = null;
      return;
    }
    final String key = _trackKey(current);
    if (_loadedPlaybackKey != key) {
      _lastListenTrackPosition = null;
      return;
    }
    if (_playCountSessionTrackKey != key) {
      _resetPlayCountSession(trackKey: key, baselinePosition: position);
      return;
    }
    if (_hasStartedCurrentTrack) {
      _lastListenTrackPosition = position;
      return;
    }
    final Duration? previous = _lastListenTrackPosition;
    _lastListenTrackPosition = position;
    if (previous == null) {
      return;
    }
    final int deltaMs = position.inMilliseconds - previous.inMilliseconds;
    if (deltaMs > 0 && deltaMs <= _maxListenDeltaMs) {
      _accumulatedActiveListenMs += deltaMs;
      if (_accumulatedActiveListenMs >= _playCountThresholdMs) {
        _notifyTrackStartedOnce(current);
      }
    }
  }

  void _notifyTrackStartedOnce(PlayableTrack track) {
    if (_hasStartedCurrentTrack) return;
    _hasStartedCurrentTrack = true;
    if (onTrackStarted != null) {
      unawaited(onTrackStarted!(track).catchError((Object _) {}));
    }
  }

  Future<bool> _retryPrimaryResolution(
    PlayableTrack track,
    int generation, {
    required bool autoPlay,
  }) async {
    if (!_isOnlineTrack(track) || _streamRefreshAttempted) return false;
    if (generation != _loadGeneration ||
        _queueManager.currentTrack?.playbackKey != _trackKey(track)) {
      return true;
    }
    _evictStream(track);
    _streamRefreshAttempted = true;
    debugPrint('Refreshing failed primary source for track ${track.trackId}.');
    await _loadAndPlayCurrentTrack(
      initialPosition: _lastKnownPosition,
      forceFreshSource: true,
      autoPlay: autoPlay,
      isAuthRetry: true,
    );
    return true;
  }

  static bool _isExplodeYouTubeProvider(String providerId) {
    final String norm = providerId.trim().toLowerCase();
    return norm == OnlineSourceProviders.youtube ||
        norm == OnlineSourceProviders.ytMusic;
  }

  static int _providerSpeedRank(String providerId) {
    return switch (providerId.trim().toLowerCase()) {
      OnlineSourceProviders.directUrl => 0,
      OnlineSourceProviders.jiosaavn => 1,
      OnlineSourceProviders.newpipe => 2,
      OnlineSourceProviders.audius => 3,
      OnlineSourceProviders.ytMusic => 4,
      OnlineSourceProviders.youtube => 5,
      _ => 6,
    };
  }

  Future<bool> _tryVerifiedFailover(
    PlayableTrack track,
    int generation, {
    required bool autoPlay,
  }) async {
    final StreamSourceResolver resolver = _streamResolver;
    if (!_isOnlineTrack(track) || resolver is! VerifiedFallbackStreamResolver) {
      return false;
    }
    final String key = _trackKey(track);
    bool isCurrent() =>
        generation == _loadGeneration &&
        _queueManager.currentTrack?.playbackKey == key;
    if (!isCurrent()) return true;
    if (_failoverInProgressGeneration == generation) return true;
    _failoverInProgressGeneration = generation;
    _streamRefreshAttempted = true;
    _loadedPlaybackKey = null;
    try {
      _VerifiedFailoverSession? session = _failoverSession;
      if (session == null || session.trackKey != key) {
        List<PlayableTrack> found;
        try {
          found = await (resolver as VerifiedFallbackStreamResolver)
              .findVerifiedFallbackTracks(track)
              .timeout(const Duration(seconds: 8));
        } catch (error) {
          debugPrint(
            'Alternate lookup failed for track ${track.trackId} (${error.runtimeType}).',
          );
          return !isCurrent();
        }
        if (!isCurrent()) return true;
        final String primaryProvider =
            track.sourceType == TrackSourceTypes.youtube
            ? OnlineSourceProviders.youtube
            : track.effectiveSourceProvider;
        final Map<String, ({PlayableTrack track, TrackMatchEvaluation eval})>
        verified =
            <String, ({PlayableTrack track, TrackMatchEvaluation eval})>{};
        for (final PlayableTrack candidate in found) {
          final String candidateProvider = candidate.effectiveSourceProvider;
          final bool sameEngine =
              candidateProvider == primaryProvider ||
              (_isExplodeYouTubeProvider(candidateProvider) &&
                  _isExplodeYouTubeProvider(primaryProvider));
          if (candidate.trackId != track.trackId ||
              candidate.sourceType != TrackSourceTypes.online ||
              (candidate.sourceUrl?.trim().isEmpty ?? true) ||
              (sameEngine && candidate.sourceUrl == track.sourceUrl) ||
              candidate.remoteFileId == track.remoteFileId) {
            continue;
          }
          final TrackMatchEvaluation? eval = VerifiedTrackMatcher.evaluate(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            candidateTitle: candidate.title,
            candidateArtist: candidate.artist,
            candidateAlbum: candidate.album,
            candidateDurationMs: candidate.durationMs,
          );
          if (eval == null) continue;
          final String descriptor = candidate.sourceUrl!.trim();
          final existing = verified[descriptor];
          if (existing == null ||
              eval.tier.index < existing.eval.tier.index ||
              (eval.tier == existing.eval.tier &&
                  eval.score > existing.eval.score)) {
            verified[descriptor] = (track: candidate, eval: eval);
          }
        }
        final ranked = verified.values.toList()
          ..sort((a, b) {
            final int byTier = a.eval.tier.index.compareTo(b.eval.tier.index);
            if (byTier != 0) return byTier;
            final int byScore = b.eval.score.compareTo(a.eval.score);
            if (byScore != 0) return byScore;
            final int aCross =
                a.track.effectiveSourceProvider != primaryProvider ? 0 : 1;
            final int bCross =
                b.track.effectiveSourceProvider != primaryProvider ? 0 : 1;
            if (aCross != bCross) return aCross.compareTo(bCross);
            final int bySpeed = _providerSpeedRank(
              a.track.effectiveSourceProvider,
            ).compareTo(_providerSpeedRank(b.track.effectiveSourceProvider));
            if (bySpeed != 0) return bySpeed;
            return a.track.remoteFileId.compareTo(b.track.remoteFileId);
          });
        session = _VerifiedFailoverSession(
          key,
          ranked
              .take(6)
              .map((entry) => (track: entry.track, tier: entry.eval.tier))
              .toList(growable: false),
        );
        _failoverSession = session;
      }
      while (session.nextIndex < session.candidates.length) {
        final ({PlayableTrack track, TrackMatchTier tier}) candidateEntry =
            session.candidates[session.nextIndex++];
        final PlayableTrack candidate = candidateEntry.track;
        if (!isCurrent()) return true;
        _emitState(processingOverride: FluteProcessingState.loading);
        try {
          final CloudStreamSource source = await _streamResolver
              .resolveTrackStream(candidate, forceRefresh: true)
              .timeout(const Duration(seconds: 5));
          if (!isCurrent()) return true;
          final Uri uri = source.streamUri;
          if (!StreamSourceValidator.isSupportedStreamUri(uri) ||
              uri.scheme == 'file') {
            throw const FormatException('Invalid alternate stream URL');
          }
          if (StreamSourceValidator.isPreviewStreamUri(uri)) {
            throw const OnlineMusicException(
              'Rejected 30-second preview stream URL.',
              code: 'preview_clip_rejected',
            );
          }
          final Duration? duration = await _serializePlayerOperation<Duration?>(
            () {
              if (!isCurrent()) return Future<Duration?>.value(null);
              return _player.setAuthenticatedSource(
                uri,
                source.headers,
                tag: _toMediaItem(track),
                initialPosition: _lastKnownPosition > Duration.zero
                    ? _lastKnownPosition
                    : null,
                byteStreamFactory: source.byteStreamFactory,
                contentLength: source.contentLength,
                contentType: source.contentType,
              );
            },
          ).timeout(const Duration(seconds: 7));
          if (!isCurrent()) return true;
          if (duration != null &&
              duration < const Duration(seconds: 30) &&
              (track.durationMs == null || track.durationMs! >= 45000)) {
            throw const OnlineMusicException(
              'Rejected short preview stream.',
              code: 'preview_clip_rejected',
            );
          }
          if (duration != null &&
              duration > Duration.zero &&
              track.durationMs != null &&
              track.durationMs! > 0) {
            final int maxAllowedDiffMs =
                candidateEntry.tier == TrackMatchTier.tier1HighConfidence
                ? VerifiedTrackMatcher.tier1DurationToleranceMs
                : VerifiedTrackMatcher.tier2DurationToleranceMs;
            if ((duration.inMilliseconds - track.durationMs!).abs() >
                maxAllowedDiffMs) {
              throw const FormatException(
                'Alternate stream duration does not match',
              );
            }
          }
          _loadedPlaybackKey = key;
          _loadedFromCache = false;
          _streamsRequiringRefresh.remove(key);
          _cacheStream(track, source);
          if (_playbackSpeed != 1.0) {
            await _serializePlayerOperation<void>(() async {
              if (isCurrent()) await _player.setSpeed(_playbackSpeed);
            });
          }
          if (autoPlay && !_userPaused) {
            _listeningSegmentTrack = track;
            _listeningSegmentStartedAt = DateTime.now();
            _ensureListenBaseline(track, fallback: _lastKnownPosition);
            await _serializePlayerOperation<void>(() async {
              if (isCurrent() && !_userPaused && _loadedPlaybackKey == key) {
                await _player.play();
              }
            });
            if (!isCurrent()) return true;
          }
          _wantPlaying = autoPlay && !_userPaused;
          _errorMessage = null;
          _noticeMessage = 'Playing a matching source from another provider.';
          _emitState();
          _persistNow();
          _prefetchNextOnlineTrackIfApplicable();
          return true;
        } catch (error) {
          if (!isCurrent()) return true;
          _evictStream(track);
          debugPrint(
            'Verified alternate failed for track ${track.trackId} (${error.runtimeType}).',
          );
          await _serializePlayerOperation<void>(() async {
            if (isCurrent()) await _player.stop();
          });
        }
      }
      return !isCurrent();
    } finally {
      if (_failoverInProgressGeneration == generation) {
        _failoverInProgressGeneration = null;
      }
    }
  }

  Future<({CloudStreamSource source, bool fromCache})>
  _resolveOrConsumePrefetch(
    PlayableTrack track, {
    required bool forceFresh,
    int retryStep = 0,
  }) async {
    final String key = _trackKey(track);
    final bool refresh = forceFresh || _streamsRequiringRefresh.contains(key);
    if (!refresh && retryStep == 0) {
      final CloudStreamSource? cached = _cachedStream(key);
      if (cached != null) {
        if (!_isOnlineTrack(track)) {
          _prefetchedSources.remove(key);
        }
        return (source: cached, fromCache: true);
      }
    } else {
      _prefetchedSources.remove(key);
      _prefetchedRamSources.remove(key)?.dispose();
    }

    final int generation = _loadGeneration;
    final CloudStreamSource source = await _streamResolver.resolveTrackStream(
      track,
      forceRefresh: refresh,
      retryStep: retryStep,
    );
    if (generation == _loadGeneration &&
        _queueManager.currentTrack?.playbackKey == key &&
        retryStep == 0) {
      _cacheStream(track, source);
    }
    return (source: source, fromCache: false);
  }

  void _evictStream(PlayableTrack track) {
    final String key = _trackKey(track);
    _prefetchedSources.remove(key);
    _prefetchedRamSources.remove(key)?.dispose();
    if (_loadedPlaybackKey == key) _loadedPlaybackKey = null;
    _streamsRequiringRefresh.add(key);
    _cacheRevision++;
    final StreamSourceResolver resolver = _streamResolver;
    if (resolver is StreamCacheControlResolver) {
      (resolver as StreamCacheControlResolver).evictTrackStream(track);
    }
  }

  static bool _supportsBitrateStepDown(PlayableTrack track) {
    if (track.sourceType != TrackSourceTypes.online) return false;
    final String provider = track.effectiveSourceProvider;
    return provider == OnlineSourceProviders.jiosaavn ||
        provider == OnlineSourceProviders.youtube ||
        provider == OnlineSourceProviders.ytMusic ||
        provider == OnlineSourceProviders.newpipe;
  }

  Future<bool> _retryFailedStream(
    PlayableTrack track,
    AudioPlayerError error, {
    required int generation,
    required bool fromCache,
    required bool autoPlay,
  }) async {
    if (generation != _loadGeneration ||
        _queueManager.currentTrack?.playbackKey != _trackKey(track)) {
      return true;
    }
    _evictStream(track);
    final PlaybackFailureKind kind = error.failureKind;
    final bool isStallTimeout = error.message.toLowerCase().contains(
      'buffering timed out',
    );
    debugPrint(
      'Playback failed for track ${track.trackId}: ${kind.name} '
      '(status ${error.httpStatus ?? 'unknown'}, cached $fromCache, stall $isStallTimeout).',
    );
    if (isStallTimeout &&
        _supportsBitrateStepDown(track) &&
        _onlineStepRetryCount < 2) {
      final int nextStep = ++_onlineStepRetryCount;
      if (nextStep >= 2) {
        _streamRefreshAttempted = true;
      }
      debugPrint(
        'Stall recovery stepping down bitrate (step $nextStep) for track ${track.trackId}.',
      );
      await _loadAndPlayCurrentTrack(
        initialPosition: _lastKnownPosition,
        forceFreshSource: true,
        autoPlay: autoPlay,
        isAuthRetry: true,
        onlineRetryStep: nextStep,
      );
      return true;
    }
    final bool explicitUnavailable =
        kind == PlaybackFailureKind.unavailable &&
        error.httpStatus != 404 &&
        error.httpStatus != 410;
    if (_streamRefreshAttempted ||
        track.sourceType == TrackSourceTypes.local ||
        (!_isOnlineTrack(track) &&
            !fromCache &&
            kind == PlaybackFailureKind.network) ||
        (!_isOnlineTrack(track) && !fromCache && explicitUnavailable)) {
      return false;
    }
    _streamRefreshAttempted = true;
    final bool shouldStepDown =
        !fromCache &&
        _supportsBitrateStepDown(track) &&
        (error.isSourceError ||
            error.httpStatus == 403 ||
            error.httpStatus == 404);
    final int retryStep = shouldStepDown ? 1 : 0;
    _onlineStepRetryCount = retryStep;
    debugPrint('Resolving track ${track.trackId} again (step $retryStep).');
    await _loadAndPlayCurrentTrack(
      initialPosition: _lastKnownPosition,
      forceFreshSource: true,
      autoPlay: autoPlay,
      isAuthRetry: true,
      onlineRetryStep: retryStep,
    );
    return true;
  }

  CloudStreamSource? _cachedStream(String key) {
    final _CachedStream? cached = _prefetchedSources[key];
    if (cached == null) return null;
    if (cached.trackKey != key || !DateTime.now().isBefore(cached.expiresAt)) {
      _prefetchedSources.remove(key);
      _prefetchedRamSources.remove(key)?.dispose();
      return null;
    }
    return cached.source;
  }

  void _cacheStream(
    PlayableTrack track,
    CloudStreamSource source, {
    bool prefetched = false,
  }) {
    // Cloud sources are only reused once after the provider resolves them.
    if (!prefetched && !_isOnlineTrack(track)) return;
    final DateTime now = DateTime.now();
    DateTime expiry = now.add(const Duration(minutes: 3));
    final DateTime? sourceExpiry = source.expiresAt;
    if (sourceExpiry != null) {
      final DateTime safeExpiry = sourceExpiry.subtract(
        const Duration(seconds: 15),
      );
      if (safeExpiry.isBefore(expiry)) expiry = safeExpiry;
    }
    if (!now.isBefore(expiry)) return;
    final String key = _trackKey(track);
    _prefetchedSources.remove(key);
    while (_prefetchedSources.length >= 24) {
      final String oldest = _prefetchedSources.keys.first;
      _prefetchedSources.remove(oldest);
      _prefetchedRamSources.remove(oldest)?.dispose();
    }
    _prefetchedSources[key] = (
      trackKey: key,
      source: source,
      expiresAt: expiry,
    );
  }

  void _onProcessingStateChanged(FluteProcessingState state) {
    if (state == FluteProcessingState.completed &&
        _handledCompletionGeneration != _loadGeneration) {
      _handledCompletionGeneration = _loadGeneration;
      _cancelStallWatchdog();
      unawaited(_handleTrackCompleted());
      return;
    }
    if ((state == FluteProcessingState.buffering ||
            (state == FluteProcessingState.loading &&
                _loadedPlaybackKey != null)) &&
        _wantPlaying) {
      _armStallWatchdog();
    } else if (state == FluteProcessingState.ready ||
        state == FluteProcessingState.idle) {
      _cancelStallWatchdog();
      if (state == FluteProcessingState.ready) {
        _drainPrefetchQueue();
      }
    }
    _emitState();
  }

  void _onPlayingChanged(bool playing) {
    if (_optimisticPlaying != null && playing == _optimisticPlaying) {
      _setOptimisticPlaying(null);
    }
    if (playing) {
      _listeningSegmentTrack ??= _queueManager.currentTrack;
      _listeningSegmentStartedAt ??= DateTime.now();
      _ensureListenBaseline(_queueManager.currentTrack, fallback: _player.position);
    } else {
      _lastListenTrackPosition = null;
      _flushListeningSlice();
      _cancelStallWatchdog();
    }
    _emitState();
  }

  void _onPositionChanged(Duration position) {
    if (position > Duration.zero) {
      _lastKnownPosition = position;
      if (_stallWatchdogPosition != null &&
          position > _stallWatchdogPosition!) {
        _cancelStallWatchdog();
      }
    }
    _trackActiveListenProgress(position);
    _maybePrefetchNextTrack(position);
    _maybeTriggerCrossfade(position);
    _emitState();
    _maybePersistThrottled();
  }

  void _flushListeningSlice() {
    final DateTime? startedAt = _listeningSegmentStartedAt;
    final PlayableTrack? track = _listeningSegmentTrack;
    _listeningSegmentStartedAt = null;
    _listeningSegmentTrack = null;
    if (startedAt == null || track == null || onListeningSlice == null) {
      return;
    }
    final Duration elapsed = DateTime.now().difference(startedAt);
    if (elapsed.inMilliseconds < 5000) {
      return;
    }
    unawaited(
      onListeningSlice!(
        track: track,
        listened: elapsed,
        isPrivateSession: _isPrivateSession,
      ).catchError((Object _) {}),
    );
  }

  void _maybeTriggerCrossfade(Duration position) {
    if (_crossfadeSeconds <= 0 ||
        _crossfadeAdvanceInProgress ||
        !_wantPlaying ||
        !_player.playing ||
        _sleepTimerEndOfTrack ||
        _queueManager.repeatMode == FluteRepeatMode.one) {
      return;
    }
    final PlayableTrack? current = _queueManager.currentTrack;
    final PlayableTrack? next = _queueManager.peekNextTrack(
      isAutoAdvance: true,
    );
    if (current == null || next == null) {
      return;
    }
    final Duration? total = _player.duration ?? current.duration;
    if (total == null || total <= Duration(seconds: _crossfadeSeconds + 4)) {
      return;
    }
    final Duration remaining = total - position;
    if (remaining <= Duration(seconds: _crossfadeSeconds) &&
        remaining > const Duration(milliseconds: 250)) {
      _crossfadeAdvanceInProgress = true;
      unawaited(_executeCrossfadeAdvance());
    }
  }

  Future<void> _executeCrossfadeAdvance() async {
    final int gen = _loadGeneration;
    try {
      await _serializePlayerOperation<void>(() async {
        if (gen != _loadGeneration) return;
        await _player.setVolume(0.35);
      });
      if (gen != _loadGeneration) return;
      await Future<void>.delayed(const Duration(milliseconds: 280));
      if (gen != _loadGeneration) {
        return;
      }
      final PlayableTrack? next = _queueManager.moveToNext(isAutoAdvance: true);
      if (next == null) {
        return;
      }
      await _serializePlayerOperation<void>(() async {
        if (gen != _loadGeneration) return;
        await _player.setVolume(1.0);
      });
      if (gen != _loadGeneration) return;
      await _loadAndPlayCurrentTrack(resetSkipChain: true);
    } catch (_) {
      if (gen == _loadGeneration) {
        await _serializePlayerOperation<void>(() async {
          if (gen != _loadGeneration) return;
          await _player.setVolume(1.0);
        });
        if (gen != _loadGeneration) return;
      }
    } finally {
      _crossfadeAdvanceInProgress = false;
    }
  }

  void _persistNow() {
    final PlaybackPersistCallback? cb = onPersistPlaybackState;
    if (cb == null || _queueManager.isEmpty) {
      return;
    }
    _lastPersistedAt = DateTime.now();
    unawaited(cb(_snapshot).catchError((Object _) {}));
  }

  void _maybePersistThrottled() {
    if (onPersistPlaybackState == null || _queueManager.isEmpty) {
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastPersistedAt == null ||
        now.difference(_lastPersistedAt!) >= const Duration(seconds: 20)) {
      _persistNow();
    }
  }

  /// Persists the current lightweight playback checkpoint during lifecycle
  /// transitions or application shutdown.
  void persistCurrentState() => _persistNow();

  void _onDurationChanged(Duration? duration) {
    final PlayableTrack? track = _queueManager.currentTrack;
    if (track != null &&
        duration != null &&
        _loadedPlaybackKey == _trackKey(track)) {
      mediaItem.add(_toMediaItem(track, durationOverride: duration));
    }
    _emitState();
  }

  Future<void> _onPlayerError(AudioPlayerError error) async {
    final PlayableTrack? track = _queueManager.currentTrack;
    if (_userPaused ||
        track == null ||
        _loadedPlaybackKey != _trackKey(track)) {
      return;
    }
    final int generation = _loadGeneration;
    if (await _retryFailedStream(
      track,
      error,
      generation: generation,
      fromCache: _loadedFromCache,
      autoPlay: _wantPlaying || _player.playing,
    )) {
      return;
    }
    if (generation != _loadGeneration) return;
    if (await _tryVerifiedFailover(
      track,
      generation,
      autoPlay: _wantPlaying || _player.playing,
    )) {
      return;
    }
    if (generation != _loadGeneration) return;
    if (!track.isStreamLink && error.isMissingFileError) {
      await _handleMissingTrack(track);
      return;
    }
    if (error.failureKind == PlaybackFailureKind.network) {
      await _handleNetworkInterruption('Connection interrupted. Tap Retry.');
      return;
    }
    if (_shouldSkipUnavailableOnlineTrack(track)) {
      await _skipUnavailableTrackWithoutPruning(track);
      return;
    }
    await _emitTerminalPlaybackError(
      _messageForAudioFailure(error),
      generation: generation,
      displayMessage: true,
    );
  }

  static const String _unavailableMessage =
      'This upload is unavailable or restricted. Search for another upload.';

  String _messageForAudioFailure(AudioPlayerError error) {
    return switch (error.failureKind) {
      PlaybackFailureKind.network => 'Connection interrupted. Tap Retry.',
      PlaybackFailureKind.expiredOrRestricted => 'The stream expired or access was restricted. Tap Retry or search for another upload.',
      PlaybackFailureKind.unavailable => _unavailableMessage,
      PlaybackFailureKind.source => 'The stream could not be read. Tap Retry.',
    };
  }

  bool _isUnavailableResolution(OnlineMusicException error) {
    return <String>{
      'video_unavailable',
      'video_unplayable',
      'youtube_negative_cache',
      'youtube_stream_blocked',
      'no_audio_stream',
      'newpipe_unavailable',
      'preview_clip_rejected',
      'jiosaavn_preview_rejected',
    }.contains(error.code);
  }

  bool _shouldSkipUnavailableOnlineTrack(PlayableTrack? track) {
    // Only halt on single-track user selection (`queue.length <= 1`);
    // playlists and albums auto-skip dead tracks cleanly.
    return !(_isUserSelectedTrack && _queueManager.length <= 1) &&
        track != null &&
        track.sourceType == TrackSourceTypes.online &&
        (_hasOtherPlayableTrack(track) || _failedKeysInSkipChain.isNotEmpty);
  }

  Future<void> _emitTerminalPlaybackError(
    String message, {
    int? generation,
    bool displayMessage = false,
  }) async {
    if (generation != null && generation != _loadGeneration) return;
    _wantPlaying = false;
    _loadedPlaybackKey = null;
    _errorMessage = displayMessage
        ? message
        : _safePlaybackError(_queueManager.currentTrack, message);
    if (_player.playing) {
      await _serializePlayerOperation<void>(_player.stop);
      if (generation != null && generation != _loadGeneration) return;
    }
    _emitState(processingOverride: FluteProcessingState.error);
  }

  String _safePlaybackError(PlayableTrack? track, String rawMessage) {
    if (track != null && track.isStreamLink) {
      return 'Playback failed. Tap Retry.';
    }
    return rawMessage;
  }

  bool _hasOtherPlayableTrack(PlayableTrack current) {
    final String currentKey = _trackKey(current);
    for (final PlayableTrack candidate in _queueManager.tracks) {
      final String key = _trackKey(candidate);
      if (key != currentKey && !_failedKeysInSkipChain.contains(key)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _skipUnavailableTrackWithoutPruning(PlayableTrack failed) async {
    final int generation = _loadGeneration;
    if (_queueManager.currentTrack == null ||
        _trackKey(_queueManager.currentTrack!) != _trackKey(failed)) {
      return;
    }
    _cancelReconnectTimer();
    _failedKeysInSkipChain.add(_trackKey(failed));
    _prefetchedSources.clear();

    final PlayableTrack? next = _queueManager.moveToNext(isAutoAdvance: true);
    if (next == null || _failedKeysInSkipChain.contains(_trackKey(next))) {
      _wantPlaying = false;
      _canRetryNetwork = true;
      _noticeMessage = 'Skipped unavailable song';
      _errorMessage = 'No playable tracks remaining in queue.';
      await _serializePlayerOperation<void>(_player.stop);
      if (generation != _loadGeneration) return;
      _emitState(processingOverride: FluteProcessingState.error);
      return;
    }

    _noticeMessage = 'Skipped unavailable song';
    _canRetryNetwork = false;
    await _loadAndPlayCurrentTrack(
      autoPlay: _wantPlaying || _player.playing,
      resetSkipChain: false,
    );
    if (generation != _loadGeneration) return;
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _cancelStallWatchdog() {
    _stallWatchdogTimer?.cancel();
    _stallWatchdogTimer = null;
    _stallWatchdogPosition = null;
  }

  void _armStallWatchdog() {
    if (_stallWatchdogTimer != null || _stallTimeout <= Duration.zero) {
      return;
    }
    final int generationAtArm = _loadGeneration;
    _stallWatchdogPosition = _lastKnownPosition;
    _stallWatchdogTimer = Timer(_stallTimeout, () {
      _stallWatchdogTimer = null;
      if (generationAtArm != _loadGeneration || !_wantPlaying || _userPaused) {
        return;
      }
      final PlayableTrack? current = _queueManager.currentTrack;
      if (current == null || current.sourceType == TrackSourceTypes.local) {
        return;
      }
      unawaited(_recoverFromStall(current));
    });
  }

  Future<void> _recoverFromStall(PlayableTrack current) async {
    _prefetchedSources.remove(_trackKey(current));
    NetworkSpeedTracker.instance.markSlow();
    if (_isOnlineTrack(current) && _loadedPlaybackKey == _trackKey(current)) {
      await _onPlayerError(
        const AudioPlayerError(message: 'Audio buffering timed out'),
      );
      return;
    }
    if (current.sourceType == TrackSourceTypes.online &&
        _onlineStepRetryCount < 3) {
      final int stepToTry = _onlineStepRetryCount;
      _onlineStepRetryCount += 1;
      await _loadAndPlayCurrentTrack(
        initialPosition: _lastKnownPosition,
        forceFreshSource: true,
        autoPlay: true,
        isAuthRetry: true,
        onlineRetryStep: stepToTry,
      );
      return;
    }
    await _loadAndPlayCurrentTrack(
      initialPosition: _lastKnownPosition,
      forceFreshSource: true,
      autoPlay: true,
      isAuthRetry: true,
    );
  }

  void _scheduleAutoReconnect() {
    _cancelReconnectTimer();
    if (_reconnectAttemptCount >= _reconnectBackoffDelays.length) {
      final PlayableTrack? current = _queueManager.currentTrack;
      if (!_isUserSelectedTrack &&
          current != null &&
          _hasOtherPlayableTrack(current)) {
        unawaited(_skipUnavailableTrackWithoutPruning(current));
      }
      return;
    }

    final Duration delay = _reconnectBackoffDelays[_reconnectAttemptCount];
    _reconnectAttemptCount += 1;
    final int generationAtSchedule = _loadGeneration;
    final Duration savedPos = _lastKnownPosition;
    final int savedOnlineStep = _onlineStepRetryCount;

    _reconnectTimer = Timer(delay, () {
      if (generationAtSchedule != _loadGeneration ||
          _queueManager.currentTrack == null) {
        return;
      }
      unawaited(
        _loadAndPlayCurrentTrack(
          initialPosition: savedPos,
          forceFreshSource: true,
          autoPlay: true,
          isAuthRetry: false,
          isReconnectAttempt: true,
          onlineRetryStep: savedOnlineStep,
          resetSkipChain: false,
        ),
      );
    });
  }

  Future<void> _handleMissingTrack(PlayableTrack track) async {
    debugPrint('Track ${track.trackId} is unavailable.');
    if (_isUserSelectedTrack && _queueManager.length <= 1) {
      await _emitTerminalPlaybackError(
        track.isStreamLink ? _unavailableMessage : 'This file is unavailable in your library. Check it and try again.',
        generation: _loadGeneration,
        displayMessage: true,
      );
      return;
    }
    final int generation = _loadGeneration;
    if (_queueManager.currentTrack == null ||
        _trackKey(_queueManager.currentTrack!) != _trackKey(track)) {
      return;
    }
    _failedKeysInSkipChain.add(_trackKey(track));
    _prefetchedSources.clear();

    final int removeIndex = _queueManager.currentIndex;
    if (removeIndex >= 0) {
      _activeQueueContextId = null;
      _queueManager.removeAt(removeIndex);
    }
    _syncAudioServiceQueue();

    try {
      await onMissingTrack?.call(track);
    } catch (_) {
      // Pruning error must not block queue recovery.
    }
    if (generation != _loadGeneration) return;

    _noticeMessage = track.isStreamLink
        ? '"${track.title}" is unavailable and was skipped.'
        : '"${track.title}" was removed from cloud storage and skipped.';
    _canRetryNetwork = false;

    final PlayableTrack? next = _queueManager.currentTrack;
    if (next == null || _failedKeysInSkipChain.contains(_trackKey(next))) {
      _wantPlaying = false;
      _lastKnownPosition = Duration.zero;
      _errorMessage = 'No playable tracks remaining in queue.';
      await _serializePlayerOperation<void>(_player.stop);
      if (generation != _loadGeneration) return;
      _emitState(processingOverride: FluteProcessingState.error);
      return;
    }

    await _loadAndPlayCurrentTrack(
      autoPlay: _wantPlaying || _player.playing,
      resetSkipChain: false,
    );
    if (generation != _loadGeneration) return;
  }

  Future<void> _handleNetworkInterruption(String _) async {
    debugPrint('Playback connection interrupted.');
    final int generation = _loadGeneration;
    _wantPlaying = false;
    _canRetryNetwork = true;
    _noticeMessage = 'Connection lost — reconnecting...';
    _errorMessage = 'Connection interrupted. Tap Retry to resume.';
    await _serializePlayerOperation<void>(() async {
      if (generation != _loadGeneration) return;
      await _player.pause();
    });
    if (generation != _loadGeneration) return;
    _emitState(processingOverride: FluteProcessingState.error);
    _scheduleAutoReconnect();
  }

  bool _isMissingCloudException(CloudStorageException error) {
    final String code = (error.code ?? '').toLowerCase();
    if (code == 'gdrive_api_404' ||
        code == 'file_not_found' ||
        code == 'file_trashed' ||
        code == 'folder_isolation_violation') {
      return true;
    }
    final String msg = error.message.toLowerCase();
    return msg.contains('404') ||
        msg.contains('not found') ||
        msg.contains('in trash') ||
        msg.contains('outside the isolated');
  }

  bool _isNetworkException(Object error) {
    if (error is io.SocketException || error is TimeoutException) {
      return true;
    }
    final String lower = error.toString().toLowerCase();
    return lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('network') ||
        lower.contains('unreachable');
  }

  Future<void> _handleTrackCompleted() async {
    if (_userPaused) return;
    if (_sleepTimerEndOfTrack) {
      _sleepTimerEndOfTrack = false;
      _wantPlaying = false;
      _noticeMessage = 'Sleep timer paused playback at end of track.';
      await _player.pause();
      _emitState();
      return;
    }

    if (_queueManager.repeatMode == FluteRepeatMode.one) {
      _handledCompletionGeneration = -1;
      _lastKnownPosition = Duration.zero;
      _resetPlayCountSession(
        trackKey: _loadedPlaybackKey,
        baselinePosition: Duration.zero,
      );
      await _player.seek(Duration.zero);
      unawaited(_player.play());
      _emitState();
      return;
    }

    _isUserSelectedTrack = false;
    PlayableTrack? next = _queueManager.moveToNext(isAutoAdvance: true);
    if (next == null &&
        _queueManager.repeatMode == FluteRepeatMode.off &&
        onRelatedTracks != null &&
        !_userPaused) {
      final List<PlayableTrack> seeds = _queueManager.tracks
          .skip((_queueManager.length - 3).clamp(0, _queueManager.length))
          .toList(growable: false);
      await _appendRelatedTracks(seeds);
      next = _queueManager.moveToNext(isAutoAdvance: true);
    }
    if (next == null) {
      _wantPlaying = false;
      await _player.pause();
      _emitState(processingOverride: FluteProcessingState.completed);
      return;
    }

    await _loadAndPlayCurrentTrack(resetSkipChain: true);
  }

  Future<void> _appendRelatedTracks(List<PlayableTrack> seeds) async {
    final RelatedTracksCallback? callback = onRelatedTracks;
    final PlayableTrack? current = _queueManager.currentTrack;
    if (callback == null || current == null || seeds.isEmpty || _userPaused) {
      return;
    }
    final int generation = _loadGeneration;
    final String currentKey = _trackKey(current);
    try {
      final List<PlayableTrack> related = await callback(seeds);
      if (generation != _loadGeneration ||
          _userPaused ||
          _queueManager.currentTrack == null ||
          _trackKey(_queueManager.currentTrack!) != currentKey ||
          related.isEmpty) {
        return;
      }
      await startRadioQueue(related);
    } catch (_) {
      // Discovery is best effort and must never interrupt the active track.
    }
  }

  /// Silently pre-warms stream sources in RAM for up to [maxCount] candidate
  /// tracks (such as Top 6 Search hits & Speed Dial) with zero local disk writes.
  void prewarmTracks(List<PlayableTrack> tracks, {int maxCount = 6}) {
    int queued = 0;
    for (final PlayableTrack candidate in tracks) {
      if (queued >= maxCount) {
        break;
      }
      if (candidate.sourceType != TrackSourceTypes.online) {
        continue;
      }
      final String provider = candidate.effectiveSourceProvider;
      if (provider == OnlineSourceProviders.deezer ||
          provider == OnlineSourceProviders.itunes ||
          provider == OnlineSourceProviders.musicBrainz) {
        continue;
      }
      final String key = _trackKey(candidate);
      if (_cachedStream(key) != null || _inflightPrefetches.contains(key)) {
        continue;
      }
      queued += 1;
      _triggerPrefetchForTrack(candidate, generationIndependent: true);
    }
  }

  void _prefetchNextOnlineTrackIfApplicable() {
    final PlayableTrack? current = _queueManager.currentTrack;
    final PlayableTrack? next = _queueManager.peekNextTrack(
      isAutoAdvance: true,
    );
    if (current != null &&
        next != null &&
        _trackKey(next) != _trackKey(current) &&
        next.sourceType == TrackSourceTypes.online) {
      _triggerPrefetchForTrack(next);
    }
  }

  void _maybePrefetchNextTrack(Duration position) {
    final PlayableTrack? current = _queueManager.currentTrack;
    if (current == null) {
      return;
    }
    final Duration? total = _player.duration ?? current.duration;
    if (total == null || total <= Duration.zero) {
      return;
    }
    final Duration remaining = total - position;
    if (remaining > _prefetchWindow) {
      return;
    }

    final PlayableTrack? next = _queueManager.peekNextTrack(
      isAutoAdvance: true,
    );
    if (next == null || next == current) {
      return;
    }

    _triggerPrefetchForTrack(next, prebufferAudio: true);
  }

  void _triggerPrefetchForTrack(
    PlayableTrack next, {
    bool generationIndependent = false,
    bool prebufferAudio = false,
  }) {
    final String key = _trackKey(next);
    if (_streamsRequiringRefresh.contains(key)) return;
    final CloudStreamSource? cached = _cachedStream(key);
    if (cached != null) {
      if (prebufferAudio) _primePrefetchedAudio(key, cached);
      return;
    }
    if (_inflightPrefetches.contains(key) || !_queuedPrefetchKeys.add(key)) {
      return;
    }
    _pendingPrefetches.add((
      track: next,
      generationIndependent: generationIndependent,
      prebufferAudio: prebufferAudio,
    ));
    _drainPrefetchQueue();
  }

  void _primePrefetchedAudio(String key, CloudStreamSource source) {
    final Stream<List<int>> Function(int start, int end)? byteStreamFactory =
        source.contentLength == null ? null : source.byteStreamFactory;
    if (byteStreamFactory == null || _prefetchedRamSources.containsKey(key)) {
      return;
    }
    _clearPrefetchedRamSources(preserveKey: key);
    final ProgressiveRamAudioSource ramSource = ProgressiveRamAudioSource(
      byteStreamFactory: byteStreamFactory,
      contentLength: source.contentLength,
      maxBytes: _upcomingTrackPrebufferBytes,
    );
    _prefetchedRamSources[key] = ramSource;
    unawaited(ramSource.prefetch());
  }

  void _markTrackInteraction() {
    _lastTrackInteractionAt = DateTime.now();
    _interactionGeneration += 1;
    _prefetchResumeTimer?.cancel();
    _prefetchResumeTimer = null;
    _pendingPrefetches.clear();
    _queuedPrefetchKeys.clear();
  }

  bool _isActiveTrackLoadingOrBuffering() {
    if (!_wantPlaying || _userPaused) {
      return false;
    }
    final FluteProcessingState state = _player.processingState;
    return state == FluteProcessingState.loading ||
        state == FluteProcessingState.buffering;
  }

  void _drainPrefetchQueue() {
    if (_prefetchResumeTimer != null || _pendingPrefetches.isEmpty) return;
    if (_isActiveTrackLoadingOrBuffering()) {
      _prefetchResumeTimer = Timer(const Duration(milliseconds: 250), () {
        _prefetchResumeTimer = null;
        _drainPrefetchQueue();
      });
      return;
    }
    final DateTime? interactionAt = _lastTrackInteractionAt;
    if (interactionAt != null) {
      final Duration sinceTap = DateTime.now().difference(interactionAt);
      const Duration priorityWindow = Duration(milliseconds: 350);
      if (sinceTap < priorityWindow) {
        _prefetchResumeTimer = Timer(priorityWindow - sinceTap, () {
          _prefetchResumeTimer = null;
          _drainPrefetchQueue();
        });
        return;
      }
    }

    while (_inflightPrefetches.length < 2 && _pendingPrefetches.isNotEmpty) {
      final ({
        PlayableTrack track,
        bool generationIndependent,
        bool prebufferAudio,
      })
      request = _pendingPrefetches.removeFirst();
      final String key = _trackKey(request.track);
      _queuedPrefetchKeys.remove(key);
      if (_streamsRequiringRefresh.contains(key) ||
          _cachedStream(key) != null ||
          _inflightPrefetches.contains(key)) {
        continue;
      }
      _inflightPrefetches.add(key);
      final int generationAtStart = _loadGeneration;
      final int interactionAtStart = _interactionGeneration;
      final int cacheRevisionAtStart = _cacheRevision;
      unawaited(
        _streamResolver
            .resolveTrackStream(request.track)
            .then((CloudStreamSource source) {
              final bool interactionIsCurrent =
                  interactionAtStart == _interactionGeneration &&
                  cacheRevisionAtStart == _cacheRevision;
              final bool loadIsCurrent =
                  request.generationIndependent ||
                  generationAtStart == _loadGeneration;
              if (interactionIsCurrent && loadIsCurrent) {
                _cacheStream(request.track, source, prefetched: true);
                if (request.prebufferAudio) {
                  _primePrefetchedAudio(key, source);
                }
              }
            })
            .catchError((Object _) {
              // Prefetch failures are non-fatal; normal resolution runs on skip.
            })
            .whenComplete(() {
              _inflightPrefetches.remove(key);
              _drainPrefetchQueue();
            }),
      );
    }
  }

  void _syncAudioServiceQueue() {
    final List<MediaItem> items = _queueManager.tracks
        .map((PlayableTrack t) => _toMediaItem(t))
        .toList(growable: false);
    queue.add(items);
    final PlayableTrack? active = _queueManager.currentTrack;
    if (active != null) {
      mediaItem.add(_toMediaItem(active));
    } else {
      mediaItem.add(null);
    }
  }

  void _emitState({
    FluteProcessingState? processingOverride,
    bool forceStopped = false,
  }) {
    final FluteProcessingState processingState = forceStopped
        ? FluteProcessingState.idle
        : processingOverride ??
              (_errorMessage != null
                  ? FluteProcessingState.error
                  : _player.processingState);

    final PlayableTrack? current = _queueManager.currentTrack;
    final Duration position = forceStopped
        ? Duration.zero
        : _canRetryNetwork
        ? _lastKnownPosition
        : _player.position;
    final Duration buffered = forceStopped
        ? Duration.zero
        : _player.bufferedPosition;
    final Duration? duration = _player.duration ?? current?.duration;
    bool isPlaying = forceStopped ? false : _player.playing;
    if (!forceStopped && _optimisticPlaying != null && _errorMessage == null) {
      final DateTime? until = _optimisticPlayingUntil;
      if (until != null && DateTime.now().isBefore(until)) {
        isPlaying = _optimisticPlaying!;
      } else {
        _setOptimisticPlaying(null);
      }
    }

    _snapshot = FlutePlaybackSnapshot(
      currentTrack: current,
      queue: _queueManager.tracks,
      currentIndex: _queueManager.currentIndex,
      activeQueueContextId: _activeQueueContextId,
      processingState: processingState,
      isPlaying: isPlaying,
      position: position,
      bufferedPosition: buffered,
      duration: duration,
      shuffleEnabled: _queueManager.shuffleEnabled,
      repeatMode: _queueManager.repeatMode,
      playbackSpeed: _playbackSpeed,
      sleepTimerRemaining: _sleepTimerRemaining,
      sleepTimerEndOfTrack: _sleepTimerEndOfTrack,
      errorMessage: _errorMessage,
      noticeMessage: _noticeMessage,
      canRetryNetwork: _canRetryNetwork,
      crossfadeSeconds: _crossfadeSeconds,
      skipSilenceEnabled: _skipSilenceEnabled,
      volumeNormalizationEnabled: _volumeNormalizationEnabled,
      isPrivateSession: _isPrivateSession,
      androidAudioSessionId: switch (_player) {
        final AdvancedAudioPlayerAdapter adv => adv.androidAudioSessionId,
        _ => null,
      },
    );

    if (!_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }

    final String platformSignature =
        '${processingState.index}|$isPlaying|${_queueManager.currentIndex}|${_queueManager.repeatMode.index}|${_queueManager.shuffleEnabled}|$_playbackSpeed|${_errorMessage ?? ''}';
    final DateTime now = DateTime.now();
    final bool shouldBroadcastPlatform =
        platformSignature != _lastAudioServiceSignature ||
        _lastAudioServiceStateAt == null ||
        now.difference(_lastAudioServiceStateAt!) >=
            const Duration(milliseconds: 950);

    if (shouldBroadcastPlatform) {
      _lastAudioServiceSignature = platformSignature;
      _lastAudioServiceStateAt = now;
      final List<MediaControl> controls = <MediaControl>[
        MediaControl.skipToPrevious,
        if (isPlaying) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ];

      playbackState.add(
        PlaybackState(
          controls: controls,
          systemActions: const <MediaAction>{
            MediaAction.playPause,
            MediaAction.play,
            MediaAction.pause,
            MediaAction.stop,
            MediaAction.seek,
            MediaAction.seekForward,
            MediaAction.seekBackward,
            MediaAction.skipToNext,
            MediaAction.skipToPrevious,
            MediaAction.setRepeatMode,
            MediaAction.setShuffleMode,
          },
          androidCompactActionIndices: const <int>[0, 1, 2],
          processingState: _toAudioServiceProcessingState(processingState),
          playing: isPlaying,
          updatePosition: position,
          bufferedPosition: buffered,
          speed: _playbackSpeed,
          queueIndex: _queueManager.currentIndex >= 0
              ? _queueManager.currentIndex
              : null,
          repeatMode: _toAudioServiceRepeatMode(_queueManager.repeatMode),
          shuffleMode: _queueManager.shuffleEnabled
              ? AudioServiceShuffleMode.all
              : AudioServiceShuffleMode.none,
          errorMessage: _errorMessage,
        ),
      );
    }
  }

  MediaItem _toMediaItem(PlayableTrack track, {Duration? durationOverride}) {
    final Uri? artUri =
        track.artworkUrl != null && track.artworkUrl!.trim().isNotEmpty
        ? Uri.tryParse(track.artworkUrl!.trim())
        : null;
    final Duration? resolvedDuration = durationOverride ?? track.duration;
    return MediaItem(
      id: track.mediaId,
      playable: true,
      title: track.title,
      album: track.album ?? 'Flute',
      artist: track.artist ?? 'Flute',
      artUri: artUri,
      duration: resolvedDuration,
      extras: <String, Object?>{
        'notification.superx.media.enable': true,
        'notification.superx.scene': 'music',
        'notification.superx.title': track.title,
        if (track.artist != null) 'notification.superx.subtitle': track.artist!,
        if (resolvedDuration != null)
          'notification.superx.durationMs': resolvedDuration.inMilliseconds,
      },
    );
  }

  String _trackKey(PlayableTrack track) => track.playbackKey;

  AudioProcessingState _toAudioServiceProcessingState(
    FluteProcessingState state,
  ) {
    return switch (state) {
      FluteProcessingState.idle => AudioProcessingState.idle,
      FluteProcessingState.loading => AudioProcessingState.loading,
      FluteProcessingState.buffering => AudioProcessingState.buffering,
      FluteProcessingState.ready => AudioProcessingState.ready,
      FluteProcessingState.completed => AudioProcessingState.completed,
      FluteProcessingState.error => AudioProcessingState.error,
    };
  }

  AudioServiceRepeatMode _toAudioServiceRepeatMode(FluteRepeatMode mode) {
    return switch (mode) {
      FluteRepeatMode.off => AudioServiceRepeatMode.none,
      FluteRepeatMode.one => AudioServiceRepeatMode.one,
      FluteRepeatMode.all => AudioServiceRepeatMode.all,
    };
  }

  FluteRepeatMode _fromAudioServiceRepeatMode(
    AudioServiceRepeatMode repeatMode,
  ) {
    return switch (repeatMode) {
      AudioServiceRepeatMode.none => FluteRepeatMode.off,
      AudioServiceRepeatMode.one => FluteRepeatMode.one,
      AudioServiceRepeatMode.all ||
      AudioServiceRepeatMode.group => FluteRepeatMode.all,
    };
  }
}
