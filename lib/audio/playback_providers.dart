import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

import '../cloud_providers/cloud_models.dart';
import '../core/database/app_database.dart';
import '../core/database/library_repository.dart';
import '../core/database/playback_state_repository.dart';
import '../core/providers/app_providers.dart';
import '../core/providers/connectivity_providers.dart';
import '../core/services/native_device_features.dart';
import '../core/services/search_click_learning_service.dart';
import '../core/services/user_taste_profile_service.dart';
import '../online_music/online_music_models.dart';
import '../online_music/online_music_provider.dart';
import '../online_music/shared_http_client.dart';
import '../online_music/track_language_detector.dart';
import 'flute_audio_handler.dart';
import 'audio_player_adapter.dart';
import 'playable_track.dart';
import 'playback_snapshot.dart';
import 'stream_source_resolver.dart';
import '../stream_links/stream_link_models.dart';

/// Optional [AudioPlayerAdapter] override for headless unit/widget tests.
@visibleForTesting
final Provider<AudioPlayerAdapter?> audioPlayerAdapterOverrideProvider =
    Provider<AudioPlayerAdapter?>((_) => null);

/// Optional audio device event stream override for headless tests.
@visibleForTesting
final Provider<Stream<String>?> audioDeviceEventsOverrideProvider =
    Provider<Stream<String>?>((_) => null);

class CarModeLaunchRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;
  void request() => state++;
}

final NotifierProvider<CarModeLaunchRequestNotifier, int>
carModeLaunchRequestProvider =
    NotifierProvider<CarModeLaunchRequestNotifier, int>(
      CarModeLaunchRequestNotifier.new,
    );

/// Provides the [StreamSourceResolver] backed by [libraryRepositoryProvider].
final Provider<StreamSourceResolver> streamSourceResolverProvider =
    Provider<StreamSourceResolver>(
      (Ref ref) =>
          LibraryStreamSourceResolver(ref.watch(libraryRepositoryProvider)),
    );

/// Provides the active [FluteAudioHandler], automatically wiring exact-second
/// playback persistence, startup restore, local Wrapped logging, volume
/// normalization, home-screen widget sync, shake-to-extend sleep timer, and
/// per-device volume memory.
final Provider<FluteAudioHandler>
audioHandlerProvider = Provider<FluteAudioHandler>((Ref ref) {
  final LibraryRepository libraryRepo = ref.watch(libraryRepositoryProvider);
  final PlaybackStateRepository stateRepo = ref.watch(
    playbackStateRepositoryProvider,
  );
  final ListeningStatsService statsService = ref.watch(
    listeningStatsServiceProvider,
  );
  final FluteAudioHandler handler = FluteAudioHandler(
    streamResolver: ref.watch(streamSourceResolverProvider),
    playerAdapter: ref.watch(audioPlayerAdapterOverrideProvider),
    onMissingTrack: (PlayableTrack track) => libraryRepo.deleteTrackByRemoteId(
      cloudType: track.cloudType,
      remoteFileId: track.remoteFileId,
    ),
    onTrackStarted: (PlayableTrack track) async {
      final bool isPrivate = ref
          .read(playbackPreferencesProvider)
          .privateSessionEnabled;
      await libraryRepo.recordTrackPlayed(
        track.trackId,
        isPrivateSession: isPrivate,
      );
      if (!isPrivate) {
        try {
          await ref
              .read(searchClickLearningServiceProvider)
              .confirmEngagedPlay(track.remoteFileId);
        } catch (_) {}
      }
    },
    onListeningSlice:
        ({
          required PlayableTrack track,
          required Duration listened,
          required bool isPrivateSession,
        }) async {
          await statsService.recordListeningEvent(
            trackId: track.trackId,
            title: track.title,
            artist: track.artist,
            listened: listened,
            isPrivateSession: isPrivateSession,
            excludedFromTaste: track.excludedFromTaste,
          );
        },
    onVolumeNormalizationChanged: (bool enabled, int? sessionId) {
      return NativeDeviceFeatures.instance.setVolumeNormalization(
        enabled: enabled,
        audioSessionId: sessionId,
      );
    },
    onRelatedTracks: (List<PlayableTrack> seeds) async {
      final List<OnlineTrackResult> results = <OnlineTrackResult>[];
      final CloudAccount? activeAccount = await libraryRepo
          .getAnyActiveAccount();
      final UserTasteProfile profile = activeAccount == null
          ? const UserTasteProfile(
              hasSavedTracks: false,
              topArtists: <String>[],
              preferredLanguages: <String>[],
            )
          : UserTasteProfile.fromTracks(
              await libraryRepo.getAllAccountTracks(activeAccount.id),
            );
      for (final PlayableTrack seedTrack in seeds.reversed.take(3)) {
        final String title = seedTrack.title.trim();
        final String? artist = seedTrack.artist?.trim();
        if (title.isEmpty) continue;
        final String seedLang = TrackLanguageDetector.detect(
          explicitLanguage: seedTrack.language,
          title: title,
          artist: artist,
          album: seedTrack.album,
        );
        try {
          results.addAll(
            await ref
                .read(onlineMusicProvider)
                .buildTasteRadioQueue(
                  OnlineTrackResult(
                    providerId:
                        seedTrack.sourceProvider ??
                        OnlineSourceProviders.jiosaavn,
                    remoteId: seedTrack.remoteFileId,
                    title: title,
                    encryptedMediaUrl: seedTrack.sourceUrl ?? '',
                    durationMs: seedTrack.durationMs,
                    artist: artist,
                    album: seedTrack.album,
                    artworkUrl: seedTrack.artworkUrl,
                    language: seedTrack.language,
                  ),
                  limit: 12,
                  tasteArtists: seedLang.isNotEmpty
                      ? profile.topArtistsForLanguage(seedLang)
                      : profile.topArtists,
                  preferredLanguages: seedLang.isNotEmpty
                      ? <String>[seedLang]
                      : profile.preferredLanguages,
                ),
          );
        } catch (_) {}
      }
      final Set<String> seen = <String>{
        for (final PlayableTrack seedTrack in seeds)
          '${seedTrack.title.toLowerCase()}|${(seedTrack.artist ?? '').toLowerCase()}',
      };
      final List<PlayableTrack> related = <PlayableTrack>[];
      for (final OnlineTrackResult result in results) {
        final String key =
            '${result.title.toLowerCase()}|${(result.artist ?? '').toLowerCase()}';
        if (!seen.add(key)) continue;
        related.add(
          PlayableTrack(
            trackId: -((result.remoteId.hashCode.abs() % 100000000) + 1),
            cloudType: seeds.first.cloudType,
            remoteFileId: LibraryRepository.onlineRemoteFileId(result),
            title: result.title,
            artist: result.artist,
            album: result.album,
            durationMs: result.durationMs,
            mimeType: 'audio/mp4',
            sourceType: TrackSourceTypes.online,
            sourceProvider: result.providerId,
            sourceUrl: result.encryptedMediaUrl,
            artworkUrl: result.artworkUrl,
            language: result.language,
          ),
        );
        if (related.length >= 18) break;
      }
      return related;
    },
    onPersistPlaybackState: (FlutePlaybackSnapshot snapshot) =>
        stateRepo.saveState(
          PersistedPlaybackState(
            queue: snapshot.queue,
            currentIndex: snapshot.currentIndex,
            positionMs: snapshot.position.inMilliseconds,
            shuffleEnabled: snapshot.shuffleEnabled,
            repeatMode: snapshot.repeatMode,
          ),
        ),
  );

  final PlaybackPreferences initialPrefs = ref.read(
    playbackPreferencesProvider,
  );
  handler.setCrossfadeSeconds(initialPrefs.crossfadeSeconds);
  handler.setSmartShuffleEnabled(initialPrefs.smartShuffleEnabled);
  handler.setPrivateSession(initialPrefs.privateSessionEnabled);
  unawaited(handler.setSkipSilenceEnabled(initialPrefs.skipSilenceEnabled));
  unawaited(
    handler.setVolumeLevelingEnabled(initialPrefs.volumeLevelingEnabled),
  );
  unawaited(
    handler.setVolumeNormalizationEnabled(
      initialPrefs.volumeNormalizationEnabled,
    ),
  );

  final ProviderSubscription<PlaybackPreferences>
  prefSub = ref.listen<PlaybackPreferences>(playbackPreferencesProvider, (
    PlaybackPreferences? prev,
    PlaybackPreferences next,
  ) {
    if (prev?.crossfadeSeconds != next.crossfadeSeconds) {
      handler.setCrossfadeSeconds(next.crossfadeSeconds);
    }
    if (prev?.smartShuffleEnabled != next.smartShuffleEnabled) {
      handler.setSmartShuffleEnabled(next.smartShuffleEnabled);
    }
    if (prev?.skipSilenceEnabled != next.skipSilenceEnabled) {
      unawaited(handler.setSkipSilenceEnabled(next.skipSilenceEnabled));
    }
    if (prev?.volumeLevelingEnabled != next.volumeLevelingEnabled) {
      unawaited(handler.setVolumeLevelingEnabled(next.volumeLevelingEnabled));
    }
    if (prev?.volumeNormalizationEnabled != next.volumeNormalizationEnabled) {
      unawaited(
        handler.setVolumeNormalizationEnabled(next.volumeNormalizationEnabled),
      );
    }
    if (prev?.privateSessionEnabled != next.privateSessionEnabled) {
      handler.setPrivateSession(next.privateSessionEnabled);
    }
  });

  // Sync Android 4x1 & 4x2 home widgets on track or play-state changes.
  String? lastWidgetSignature;
  final StreamSubscription<FlutePlaybackSnapshot>
  widgetSyncSub = handler.snapshotStream.listen((FlutePlaybackSnapshot s) {
    final String sig =
        '${s.currentTrack?.remoteFileId}|${s.currentTrack?.title}|${s.currentTrack?.artist}|${s.currentTrack?.artworkUrl}|${s.isPlaying}';
    if (sig == lastWidgetSignature) {
      return;
    }
    lastWidgetSignature = sig;
    unawaited(
      NativeDeviceFeatures.instance.updateHomeWidgets(
        title: s.currentTrack?.title,
        artist: s.currentTrack?.artist,
        artworkUrl: s.currentTrack?.artworkUrl,
        isPlaying: s.isPlaying,
        hasTrack: s.currentTrack != null,
      ),
    );
  });

  NativeDeviceFeatures.instance.setWidgetActionHandler((String action) {
    switch (action) {
      case 'play_pause':
        unawaited(
          handler.currentSnapshot.isPlaying ? handler.pause() : handler.play(),
        );
      case 'next':
        unawaited(handler.skipToNext());
      case 'prev':
        unawaited(handler.skipToPrevious());
    }
  });

  // Shake-to-Extend Sleep Timer (+10m) listener
  final StreamSubscription<void> shakeSub = NativeDeviceFeatures
      .instance
      .onShakeDetected
      .listen((_) {
        if (handler.currentSnapshot.hasSleepTimer) {
          handler.extendSleepTimerBy(const Duration(minutes: 10));
        }
      });

  // Per-Device Volume Memory + Bluetooth Disconnect Pause / Optional Auto-Resume
  String? lastAudioDevice;
  final Stream<String> audioDeviceStream =
      ref.watch(audioDeviceEventsOverrideProvider) ??
      NativeDeviceFeatures.instance.onAudioDeviceChanged;
  final StreamSubscription<String> deviceSub = audioDeviceStream.listen((
    String event,
  ) async {
    if (event.startsWith('disconnected:bluetooth')) {
      if (handler.currentSnapshot.isPlaying) {
        await handler.pauseForInterruption();
      }
      return;
    }
    if (event.startsWith('connected:bluetooth')) {
      if (ref.read(playbackPreferencesProvider).bluetoothAutoCarModeEnabled) {
        ref.read(carModeLaunchRequestProvider.notifier).request();
      }
      final bool autoResume = ref
          .read(playbackPreferencesProvider)
          .bluetoothAutoResumeEnabled;
      if (autoResume &&
          !handler.isUserPaused &&
          handler.currentSnapshot.currentTrack != null &&
          !handler.currentSnapshot.isPlaying) {
        await handler.play();
      }
      return;
    }
    final String newDevice = event;
    if (lastAudioDevice != null && lastAudioDevice != newDevice) {
      final double? prevVol = await NativeDeviceFeatures.instance
          .getSystemMediaVolume();
      if (prevVol != null) {
        await ref
            .read(playbackPreferencesProvider.notifier)
            .saveDeviceVolume(lastAudioDevice!, prevVol);
      }
    }
    lastAudioDevice = newDevice;
    final double? savedVol = ref
        .read(playbackPreferencesProvider)
        .deviceVolumes[newDevice];
    if (savedVol != null) {
      await NativeDeviceFeatures.instance.setSystemMediaVolume(savedVol);
    }
  });

  unawaited(
    stateRepo
        .loadState()
        .then((PersistedPlaybackState? saved) async {
          if (saved == null) {
            return;
          }
          await handler.restoreSavedState(
            queue: saved.queue,
            currentIndex: saved.currentIndex,
            position: Duration(milliseconds: saved.positionMs),
            shuffleEnabled: saved.shuffleEnabled,
            repeatMode: saved.repeatMode,
          );
        })
        .catchError((Object _) {}),
  );
  final ProviderSubscription<bool> connectivityRetrySub = ref.listen<bool>(
    connectivityControllerProvider.select((ConnectivityState s) => s.isOnline),
    (bool? prevOnline, bool isOnline) {
      unawaited(ref.read(activeNetworkTransportProvider.notifier).refresh());
      if (prevOnline == false && isOnline) {
        SharedHttpClientPool.instance.reset();
        if (handler.currentSnapshot.canRetryNetwork && !handler.isUserPaused) {
          unawaited(handler.retryPlayback());
        }
      }
    },
  );

  ref.onDispose(() {
    prefSub.close();
    connectivityRetrySub.close();
    widgetSyncSub.cancel();
    shakeSub.cancel();
    deviceSub.cancel();
    handler.dispose();
  });
  return handler;
});

/// Riverpod controller exposing reactive [FlutePlaybackSnapshot] state and
/// playback/queue commands to the UI layer.
class PlaybackController extends Notifier<FlutePlaybackSnapshot> {
  int _playPauseSeq = 0;
  int _inFlightPlayPauseCount = 0;
  bool? _pendingPlayIntent;

  @override
  FlutePlaybackSnapshot build() {
    final FluteAudioHandler handler = ref.watch(audioHandlerProvider);
    final StreamSubscription<FlutePlaybackSnapshot> subscription = handler
        .snapshotStream
        .listen((FlutePlaybackSnapshot snapshot) {
          final bool? pending = _pendingPlayIntent;
          if (pending != null) {
            if (_inFlightPlayPauseCount == 0 && snapshot.isPlaying == pending) {
              _pendingPlayIntent = null;
              state = snapshot;
            } else {
              state = snapshot.copyWith(isPlaying: pending);
            }
          } else {
            state = snapshot;
          }
        });
    ref.onDispose(subscription.cancel);
    return handler.currentSnapshot;
  }

  FluteAudioHandler get _handler => ref.read(audioHandlerProvider);

  /// One-shot events emitted when the active multi-track queue is replaced.
  Stream<void> get queueReplacedStream => _handler.queueReplacedStream;

  /// Restores the previous queue when its five-second undo window is open.
  Future<bool> restorePreviousQueue() => _handler.restorePreviousQueue();

  /// Replaces the queue with [tracks] and starts playback at [startIndex]
  /// (optionally resuming at [initialPosition]).
  Future<void> playTracks(
    List<PlayableTrack> tracks, {
    int startIndex = 0,
    int? expectedTrackId,
    Duration initialPosition = Duration.zero,
    bool seedRelatedRadio = true,
    String? queueContextId = 'search',
    bool isUserSelectedTrack = true,
  }) {
    return _handler.playTracks(
      tracks,
      startIndex: startIndex,
      expectedTrackId: expectedTrackId,
      initialPosition: initialPosition,
      seedRelatedRadio: seedRelatedRadio,
      queueContextId: queueContextId,
      isUserSelectedTrack: isUserSelectedTrack,
    );
  }

  /// Convenience wrapper converting Drift [Track] rows to [PlayableTrack]s.
  Future<void> playDriftTracks(
    List<Track> tracks, {
    int startIndex = 0,
    int? expectedTrackId,
    Duration initialPosition = Duration.zero,
    String? queueContextId = 'library',
    bool isUserSelectedTrack = true,
  }) {
    ref.read(tasteRadioSeedProvider.notifier).clear();
    final List<PlayableTrack> mapped = tracks
        .map(PlayableTrack.fromTrack)
        .toList(growable: false);
    return _handler.playTracks(
      mapped,
      startIndex: startIndex,
      expectedTrackId: expectedTrackId,
      initialPosition: initialPosition,
      seedRelatedRadio: false,
      queueContextId: queueContextId,
      isUserSelectedTrack: isUserSelectedTrack,
    );
  }

  /// Enables shuffle (if off) and starts shuffled playback of [tracks].
  Future<void> playDriftTracksShuffled(List<Track> tracks) async {
    if (tracks.isEmpty) {
      return;
    }
    ref.read(tasteRadioSeedProvider.notifier).clear();
    if (!state.shuffleEnabled) {
      await toggleShuffle();
    }
    final int startIndex = Random().nextInt(tracks.length);
    await playDriftTracks(tracks, startIndex: startIndex);
  }

  /// Replaces upcoming tracks with [radioTracks] without interrupting the
  /// currently playing song.
  Future<void> startRadioQueue(List<PlayableTrack> radioTracks) {
    return _handler.startRadioQueue(radioTracks);
  }

  /// Inserts [track] right after the currently playing track.
  Future<void> playNext(PlayableTrack track) => _handler.enqueueNext(track);

  /// Appends [track] to the end of the queue.
  Future<void> addToQueue(PlayableTrack track) => _handler.enqueueLast(track);

  /// Removes the track at [index] from the queue.
  Future<void> removeFromQueue(int index) => _handler.removeFromQueueAt(index);

  /// Moves a queue item from [oldIndex] to target [newIndex].
  void reorderQueue(int oldIndex, int newIndex) =>
      _handler.reorderQueue(oldIndex, newIndex);

  /// Clears the queue and stops playback.
  Future<void> clearQueue() {
    ref.read(tasteRadioSeedProvider.notifier).clear();
    return _handler.clearQueue();
  }

  /// Toggles between playing and paused.
  Future<void> togglePlayPause() {
    HapticFeedback.selectionClick();
    return _applyPlayIntent(!state.isPlaying);
  }

  /// Starts or resumes playback.
  Future<void> play() => _applyPlayIntent(true);

  /// Pauses playback.
  Future<void> pause() => _applyPlayIntent(false);

  Future<void> _applyPlayIntent(bool nextPlaying) async {
    final int seq = ++_playPauseSeq;
    _inFlightPlayPauseCount++;
    _pendingPlayIntent = nextPlaying;
    state = state.copyWith(isPlaying: nextPlaying);
    try {
      if (nextPlaying) {
        await _handler.play();
      } else {
        await _handler.pause();
      }
    } catch (_) {
      if (seq == _playPauseSeq) {
        _pendingPlayIntent = null;
        state = _handler.currentSnapshot;
      }
      rethrow;
    } finally {
      _inFlightPlayPauseCount = (_inFlightPlayPauseCount - 1).clamp(0, 1 << 20);
      if (_inFlightPlayPauseCount == 0 &&
          seq == _playPauseSeq &&
          _handler.currentSnapshot.isPlaying == nextPlaying) {
        _pendingPlayIntent = null;
      }
    }
  }

  /// Stops playback and resets position.
  Future<void> stop() => _handler.stop();

  /// Seeks within the currently playing track.
  Future<void> seek(Duration position) => _handler.seek(position);

  /// Flushes the current resume checkpoint without waiting for the next timer.
  void persistCurrentState() => _handler.persistCurrentState();

  /// Skips to the next track in the queue.
  Future<void> skipToNext() => _handler.skipToNext();

  /// Restarts or skips to the previous track.
  Future<void> skipToPrevious() => _handler.skipToPrevious();

  /// Jumps directly to [index] in the active queue.
  Future<void> skipToIndex(int index) => _handler.skipToQueueItem(index);

  /// Toggles artist/album-spaced Smart Shuffle.
  Future<void> toggleShuffle() => _handler.toggleShuffle();

  /// Cycles repeat mode (`off` -> `all` -> `one` -> `off`).
  Future<void> cycleRepeatMode() => _handler.cycleRepeatMode();

  /// Sets playback speed (`0.75x`, `1.0x`, `1.25x`, `1.5x`, `2.0x`).
  Future<void> setPlaybackSpeed(double speed) =>
      _handler.setPlaybackSpeed(speed);

  /// Sets or clears the sleep timer.
  void setSleepTimer(SleepTimerOption option) => _handler.setSleepTimer(option);

  /// Updates track title in the active queue after renaming a song.
  void updateTrackTitle(int trackId, String newTitle) =>
      _handler.updateTrackTitle(trackId, newTitle);

  /// Removes deleted tracks from active queue/playback.
  Future<void> removeDeletedTracks(Set<String> remoteFileIds) =>
      _handler.removeDeletedTracks(remoteFileIds);

  /// Pre-warms stream metadata in RAM for up to 3 tracks (e.g. top Search hits)
  /// without saving any audio files to disk.
  void prewarmTracks(List<PlayableTrack> tracks, {int maxCount = 4}) {
    _handler.prewarmTracks(tracks, maxCount: maxCount);
  }

  /// Retries playback from the last preserved position after a network drop.
  Future<void> retryPlayback() => _handler.retryPlayback();

  /// Clears any transient notice message after the UI displays it.
  void clearNotice() => _handler.clearNotice();

  /// Extends an active sleep timer by [delta] (e.g. 10 min on Shake).
  bool extendSleepTimerBy(Duration delta) => _handler.extendSleepTimerBy(delta);

  /// Updates Crossfade/AutoMix seconds (`0` = Off, `1..6`).
  Future<void> setCrossfadeSeconds(int seconds) => ref
      .read(playbackPreferencesProvider.notifier)
      .setCrossfadeSeconds(seconds);

  /// Enables/disables Skip Silence.
  Future<void> setSkipSilenceEnabled(bool enabled) => ref
      .read(playbackPreferencesProvider.notifier)
      .setSkipSilenceEnabled(enabled);

  /// Enables/disables native smart volume leveling.
  Future<void> setVolumeLevelingEnabled(bool enabled) => ref
      .read(playbackPreferencesProvider.notifier)
      .setVolumeLevelingEnabled(enabled);

  /// Enables/disables Consistent Volume Normalization.
  Future<void> setVolumeNormalizationEnabled(bool enabled) => ref
      .read(playbackPreferencesProvider.notifier)
      .setVolumeNormalizationEnabled(enabled);

  /// Toggles Private / Incognito listening session.
  Future<void> setPrivateSessionEnabled(bool enabled) => ref
      .read(playbackPreferencesProvider.notifier)
      .setPrivateSessionEnabled(enabled);

  /// Saves the current active queue + position as a named independent queue.
  Future<SavedQueue?> saveCurrentQueue(String name) async {
    if (state.queue.isEmpty) {
      return null;
    }
    return ref
        .read(playbackStateRepositoryProvider)
        .saveNamedQueue(
          name: name,
          state: PersistedPlaybackState(
            queue: state.queue,
            currentIndex: state.currentIndex < 0 ? 0 : state.currentIndex,
            positionMs: state.position.inMilliseconds,
            shuffleEnabled: state.shuffleEnabled,
            repeatMode: state.repeatMode,
          ),
        );
  }

  /// Switches playback to a saved independent [SavedQueue] snapshot.
  Future<void> switchToSavedQueue(SavedQueue saved) async {
    final PersistedPlaybackState? decoded = ref
        .read(playbackStateRepositoryProvider)
        .decodeSavedQueue(saved);
    if (decoded == null || decoded.queue.isEmpty) {
      return;
    }
    await _handler.switchToQueueSnapshot(
      queue: decoded.queue,
      currentIndex: decoded.currentIndex,
      position: Duration(milliseconds: decoded.positionMs),
      shuffleEnabled: decoded.shuffleEnabled,
      repeatMode: decoded.repeatMode,
      autoPlay: true,
    );
  }

  /// Deletes a saved independent queue by [id].
  Future<void> deleteSavedQueue(int id) =>
      ref.read(playbackStateRepositoryProvider).deleteSavedQueue(id);
}

/// Active taste-based radio seed & selected mood steerer for Up Next.
typedef TasteRadioSeedState = ({
  OnlineTrackResult seed,
  TasteRadioMood mood,
  CloudProviderType cloudType,
});

/// Tracks the current taste-based radio seed so the **Up Next** sheet can
/// steer upcoming recommendations (**Same Artist**, **More Like This**,
/// **Chill Switch**) in 1 tap.
class TasteRadioSeedController extends Notifier<TasteRadioSeedState?> {
  @override
  TasteRadioSeedState? build() => null;

  void setSeed({
    required OnlineTrackResult seed,
    required CloudProviderType cloudType,
    TasteRadioMood mood = TasteRadioMood.moreLikeThis,
  }) {
    state = (seed: seed, mood: mood, cloudType: cloudType);
  }

  void setMood(TasteRadioMood mood) {
    final TasteRadioSeedState? current = state;
    if (current != null && current.mood != mood) {
      state = (seed: current.seed, mood: mood, cloudType: current.cloudType);
    }
  }

  void clear() {
    state = null;
  }
}

/// Exposes the active taste-based radio seed for Up-Next Mood Steerer.
final NotifierProvider<TasteRadioSeedController, TasteRadioSeedState?>
tasteRadioSeedProvider =
    NotifierProvider<TasteRadioSeedController, TasteRadioSeedState?>(
      TasteRadioSeedController.new,
    );

/// Watches all saved independent queues for Up Next queue switching.
final StreamProvider<List<SavedQueue>> savedQueuesProvider =
    StreamProvider<List<SavedQueue>>(
      (Ref ref) =>
          ref.watch(playbackStateRepositoryProvider).watchSavedQueues(),
    );

/// Provides the reactive [PlaybackController] and [FlutePlaybackSnapshot].
final NotifierProvider<PlaybackController, FlutePlaybackSnapshot>
playbackControllerProvider =
    NotifierProvider<PlaybackController, FlutePlaybackSnapshot>(
      PlaybackController.new,
    );
