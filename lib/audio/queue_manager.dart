import 'dart:math';

import 'playable_track.dart';

/// Supported queue repeat modes.
enum FluteRepeatMode { off, one, all }

/// Pure-Dart playback queue and non-destructive Fisher-Yates shuffle manager.
class QueueManager {
  /// Creates a [QueueManager] with an optional [random] generator for testing.
  QueueManager({Random? random}) : _random = random ?? Random();

  final Random _random;

  List<PlayableTrack> _originalTracks = <PlayableTrack>[];
  List<PlayableTrack> _activeTracks = <PlayableTrack>[];
  int _currentIndex = -1;
  bool _shuffleEnabled = false;
  bool _smartShuffleEnabled = true;
  FluteRepeatMode _repeatMode = FluteRepeatMode.off;
  final List<String> _recentShuffleHistoryKeys = <String>[];

  static const int _maxShuffleHistory = 16;

  /// Records [track] into recent playback memory so **"Fewer Repeats" Smart
  /// Shuffle** avoids repeating recently played tracks until fresher songs play.
  void recordPlayedForShuffle(PlayableTrack track) {
    final String key = _trackHistoryKey(track);
    _recentShuffleHistoryKeys.remove(key);
    _recentShuffleHistoryKeys.add(key);
    if (_recentShuffleHistoryKeys.length > _maxShuffleHistory) {
      _recentShuffleHistoryKeys.removeAt(0);
    }
  }

  /// Unmodifiable view of the active playback queue.
  List<PlayableTrack> get tracks =>
      List<PlayableTrack>.unmodifiable(_activeTracks);

  /// Unmodifiable view of the original unshuffled order.
  List<PlayableTrack> get originalTracks =>
      List<PlayableTrack>.unmodifiable(_originalTracks);

  /// Active queue index, or `-1` when empty.
  int get currentIndex => _currentIndex;

  /// Currently active track, or `null` when the queue is empty.
  PlayableTrack? get currentTrack =>
      (_currentIndex >= 0 && _currentIndex < _activeTracks.length)
      ? _activeTracks[_currentIndex]
      : null;

  /// Whether Fisher-Yates shuffle is currently enabled.
  bool get shuffleEnabled => _shuffleEnabled;

  /// Whether artist/album spacing and play-count weighting are active.
  bool get smartShuffleEnabled => _smartShuffleEnabled;

  /// Updates Smart Anti-Repeat behavior without changing the saved source order.
  void setSmartShuffleEnabled(bool enabled) {
    if (_smartShuffleEnabled == enabled) return;
    _smartShuffleEnabled = enabled;
    if (!_shuffleEnabled || _activeTracks.isEmpty) return;
    final PlayableTrack? active = currentTrack;
    if (active == null) return;
    final int activeOriginalIndex = _indexOfTrack(_originalTracks, active);
    final List<PlayableTrack> remaining = <PlayableTrack>[
      for (int i = 0; i < _originalTracks.length; i++)
        if (i != activeOriginalIndex) _originalTracks[i],
    ];
    if (_smartShuffleEnabled) {
      _smartShuffle(remaining, leadingTrack: active);
    } else {
      _fisherYatesShuffle(remaining);
    }
    _activeTracks = <PlayableTrack>[active, ...remaining];
    _currentIndex = 0;
  }

  /// Active repeat mode.
  FluteRepeatMode get repeatMode => _repeatMode;

  /// Whether the queue has no tracks.
  bool get isEmpty => _activeTracks.isEmpty;

  /// Number of tracks in the queue.
  int get length => _activeTracks.length;

  /// Replaces the queue with [tracks] and sets playback to [startIndex].
  ///
  /// When [shuffleEnabled] is `true`, the selected track is pinned at index `0`
  /// and the remaining tracks are Fisher-Yates shuffled.
  PlayableTrack? playNow(List<PlayableTrack> tracks, {int startIndex = 0}) {
    if (tracks.isEmpty) {
      clear();
      return null;
    }

    if (startIndex < 0 || startIndex >= tracks.length) {
      return null;
    }
    final int clampedIndex = startIndex;
    _originalTracks = List<PlayableTrack>.of(tracks);

    if (_shuffleEnabled) {
      final PlayableTrack chosen = tracks[clampedIndex];
      final List<PlayableTrack> remaining = <PlayableTrack>[
        ...tracks.take(clampedIndex),
        ...tracks.skip(clampedIndex + 1),
      ];
      if (_smartShuffleEnabled) {
        _smartShuffle(remaining, leadingTrack: chosen);
      } else {
        _fisherYatesShuffle(remaining);
      }
      _activeTracks = <PlayableTrack>[chosen, ...remaining];
      _currentIndex = 0;
    } else {
      _activeTracks = List<PlayableTrack>.of(tracks);
      _currentIndex = clampedIndex;
    }

    return currentTrack;
  }

  /// Inserts [track] immediately after the currently playing track.
  ///
  /// If the queue is empty, [track] becomes the current track at index `0`.
  void playNext(PlayableTrack track) {
    if (_activeTracks.isEmpty) {
      _originalTracks = <PlayableTrack>[track];
      _activeTracks = <PlayableTrack>[track];
      _currentIndex = 0;
      return;
    }

    final int insertActiveAt = (_currentIndex + 1).clamp(
      0,
      _activeTracks.length,
    );
    final PlayableTrack? anchor = currentTrack;
    _activeTracks.insert(insertActiveAt, track);

    if (anchor == null) {
      _originalTracks.add(track);
    } else {
      final int anchorOriginalIndex = _indexOfTrack(_originalTracks, anchor);
      if (anchorOriginalIndex >= 0) {
        _originalTracks.insert(anchorOriginalIndex + 1, track);
      } else {
        _originalTracks.add(track);
      }
    }
  }

  /// Appends [track] to the end of the queue.
  ///
  /// If the queue is empty, [track] becomes the current track at index `0`.
  void addToQueue(PlayableTrack track) {
    if (_activeTracks.isEmpty) {
      _originalTracks = <PlayableTrack>[track];
      _activeTracks = <PlayableTrack>[track];
      _currentIndex = 0;
      return;
    }

    _activeTracks.add(track);
    _originalTracks.add(track);
  }

  /// Removes the track at [index] from the queue and returns it, or `null`
  /// if [index] is out of bounds.
  PlayableTrack? removeAt(int index) {
    if (index < 0 || index >= _activeTracks.length) {
      return null;
    }

    final PlayableTrack removed = _activeTracks.removeAt(index);
    final int originalIdx = _indexOfTrack(_originalTracks, removed);
    if (originalIdx >= 0) {
      _originalTracks.removeAt(originalIdx);
    }

    if (_activeTracks.isEmpty) {
      _currentIndex = -1;
    } else if (index < _currentIndex) {
      _currentIndex -= 1;
    } else if (index == _currentIndex) {
      _currentIndex = _currentIndex.clamp(0, _activeTracks.length - 1);
    }

    return removed;
  }

  /// Moves a track from [oldIndex] to target [newIndex] in the active queue
  /// while keeping [currentIndex] pointing to the currently playing track.
  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= _activeTracks.length ||
        newIndex < 0 ||
        newIndex >= _activeTracks.length ||
        oldIndex == newIndex) {
      return;
    }

    final PlayableTrack moved = _activeTracks.removeAt(oldIndex);
    _activeTracks.insert(newIndex, moved);

    if (_currentIndex == oldIndex) {
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      _currentIndex -= 1;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      _currentIndex += 1;
    }

    if (!_shuffleEnabled) {
      _originalTracks = List<PlayableTrack>.of(_activeTracks);
    }
  }

  /// Clears all tracks and resets [currentIndex] to `-1`.
  void clear() {
    _originalTracks.clear();
    _activeTracks.clear();
    _currentIndex = -1;
  }

  /// Replaces matching entries by `trackId` across active and original queues
  /// (for example after renaming a song).
  void updateTrackMetadata(PlayableTrack updated) {
    for (int i = 0; i < _activeTracks.length; i++) {
      if (_activeTracks[i].trackId == updated.trackId) {
        _activeTracks[i] = updated;
      }
    }
    for (int i = 0; i < _originalTracks.length; i++) {
      if (_originalTracks[i].trackId == updated.trackId) {
        _originalTracks[i] = updated;
      }
    }
  }

  /// Jumps directly to [index] and returns the selected track, or `null` if
  /// [index] is invalid.
  PlayableTrack? jumpTo(int index) {
    if (index < 0 || index >= _activeTracks.length) {
      return null;
    }
    _currentIndex = index;
    return _activeTracks[_currentIndex];
  }

  /// Enables or disables non-destructive Fisher-Yates shuffle.
  ///
  /// - Enabling pins [currentTrack] at index `0` and shuffles the remaining
  ///   tracks.
  /// - Disabling restores the exact original order while keeping [currentIndex]
  ///   pointed at [currentTrack].
  void setShuffleEnabled(bool enabled) {
    if (_shuffleEnabled == enabled) {
      return;
    }
    _shuffleEnabled = enabled;

    if (_activeTracks.isEmpty) {
      _currentIndex = -1;
      return;
    }

    final PlayableTrack? active = currentTrack;
    if (enabled) {
      if (active == null) {
        if (_smartShuffleEnabled) {
          _smartShuffle(_activeTracks);
        } else {
          _fisherYatesShuffle(_activeTracks);
        }
        _currentIndex = 0;
        return;
      }

      final int activeOrigIndex = _indexOfTrack(_originalTracks, active);
      final List<PlayableTrack> remaining = <PlayableTrack>[];
      for (int i = 0; i < _originalTracks.length; i++) {
        if (i != activeOrigIndex) {
          remaining.add(_originalTracks[i]);
        }
      }
      if (_smartShuffleEnabled) {
        _smartShuffle(remaining, leadingTrack: active);
      } else {
        _fisherYatesShuffle(remaining);
      }
      _activeTracks = <PlayableTrack>[active, ...remaining];
      _currentIndex = 0;
    } else {
      _activeTracks = List<PlayableTrack>.of(_originalTracks);
      if (active == null) {
        _currentIndex = _activeTracks.isEmpty ? -1 : 0;
      } else {
        final int restoredIndex = _indexOfTrack(_activeTracks, active);
        _currentIndex = restoredIndex >= 0 ? restoredIndex : 0;
      }
    }
  }

  /// Toggles shuffle and returns the updated state.
  bool toggleShuffle() {
    setShuffleEnabled(!_shuffleEnabled);
    return _shuffleEnabled;
  }

  /// Sets [repeatMode].
  void setRepeatMode(FluteRepeatMode mode) {
    _repeatMode = mode;
  }

  /// Cycles repeat mode in order: `off` -> `all` -> `one` -> `off`.
  FluteRepeatMode cycleRepeatMode() {
    final FluteRepeatMode next = switch (_repeatMode) {
      FluteRepeatMode.off => FluteRepeatMode.all,
      FluteRepeatMode.all => FluteRepeatMode.one,
      FluteRepeatMode.one => FluteRepeatMode.off,
    };
    _repeatMode = next;
    return next;
  }

  /// Peeks at the next track without mutating [currentIndex].
  PlayableTrack? peekNextTrack({bool isAutoAdvance = true}) {
    final int? nextIdx = _resolveNextIndex(isAutoAdvance: isAutoAdvance);
    return nextIdx == null ? null : _activeTracks[nextIdx];
  }

  /// Advances [currentIndex] to the next track and returns it, or `null` if
  /// the end of the queue has been reached.
  PlayableTrack? moveToNext({bool isAutoAdvance = false}) {
    final int? nextIdx = _resolveNextIndex(isAutoAdvance: isAutoAdvance);
    if (nextIdx == null) {
      return null;
    }
    _currentIndex = nextIdx;
    return _activeTracks[_currentIndex];
  }

  /// Moves [currentIndex] to the previous track (wrapping when
  /// [FluteRepeatMode.all] is active) and returns it, or `null` if empty.
  PlayableTrack? moveToPrevious() {
    if (_activeTracks.isEmpty || _currentIndex < 0) {
      return null;
    }
    if (_currentIndex > 0) {
      _currentIndex -= 1;
      return _activeTracks[_currentIndex];
    }
    if (_repeatMode == FluteRepeatMode.all) {
      _currentIndex = _activeTracks.length - 1;
      return _activeTracks[_currentIndex];
    }
    _currentIndex = 0;
    return _activeTracks[0];
  }

  int? _resolveNextIndex({required bool isAutoAdvance}) {
    if (_activeTracks.isEmpty || _currentIndex < 0) {
      return null;
    }
    if (isAutoAdvance && _repeatMode == FluteRepeatMode.one) {
      return _currentIndex;
    }
    if (_currentIndex + 1 < _activeTracks.length) {
      return _currentIndex + 1;
    }
    if (_repeatMode == FluteRepeatMode.all) {
      return 0;
    }
    return null;
  }

  /// Restores an unplayed/paused queue & repeat/shuffle order directly for
  /// Exact-Second Resume without altering the caller-supplied track order.
  PlayableTrack? restoreQueueState({
    required List<PlayableTrack> tracks,
    required int currentIndex,
    bool shuffleEnabled = false,
    FluteRepeatMode repeatMode = FluteRepeatMode.off,
  }) {
    if (tracks.isEmpty) {
      clear();
      return null;
    }
    _originalTracks = List<PlayableTrack>.of(tracks);
    _activeTracks = List<PlayableTrack>.of(tracks);
    _currentIndex = currentIndex.clamp(0, tracks.length - 1);
    _shuffleEnabled = shuffleEnabled;
    _repeatMode = repeatMode;
    return currentTrack;
  }

  /// Smart Shuffle ("Fewer Repeats"): prioritizes tracks outside
  /// [_recentShuffleHistoryKeys], randomizes within artist groups, and greedily
  /// interleaves buckets so consecutive tracks do not share the same normalized
  /// artist or album whenever alternatives exist.
  void _smartShuffle(List<PlayableTrack> list, {PlayableTrack? leadingTrack}) {
    if (list.length <= 1) {
      return;
    }

    final Set<String> cooldownSet = _recentShuffleHistoryKeys.toSet();
    final List<PlayableTrack> fresh = <PlayableTrack>[];
    final List<PlayableTrack> recent = <PlayableTrack>[];
    for (final PlayableTrack track in list) {
      if (cooldownSet.contains(_trackHistoryKey(track))) {
        recent.add(track);
      } else {
        fresh.add(track);
      }
    }

    if (fresh.isNotEmpty && recent.isNotEmpty) {
      _shuffleWithArtistSpacing(fresh, leadingTrack: leadingTrack);
      _shuffleWithArtistSpacing(
        recent,
        leadingTrack: fresh.isNotEmpty ? fresh.last : leadingTrack,
      );
      list
        ..clear()
        ..addAll(fresh)
        ..addAll(recent);
      return;
    }

    _shuffleWithArtistSpacing(list, leadingTrack: leadingTrack);
  }

  void _shuffleWithArtistSpacing(
    List<PlayableTrack> list, {
    PlayableTrack? leadingTrack,
  }) {
    if (list.length <= 1) {
      return;
    }

    final Map<String, List<PlayableTrack>> buckets =
        <String, List<PlayableTrack>>{};
    for (final PlayableTrack track in list) {
      final String key =
          _artistKey(track) ??
          _albumKey(track) ??
          'id:${track.trackId}:${track.remoteFileId}';
      buckets.putIfAbsent(key, () => <PlayableTrack>[]).add(track);
    }

    final List<List<PlayableTrack>> activeBuckets = buckets.values.toList(
      growable: true,
    );
    for (final List<PlayableTrack> group in activeBuckets) {
      _fisherYatesShuffle(group);
    }
    _shuffleBucketList(activeBuckets);

    final List<PlayableTrack> result = <PlayableTrack>[];
    PlayableTrack? prev = leadingTrack;

    while (activeBuckets.isNotEmpty) {
      final List<int> cleanIndices = <int>[];
      for (int i = 0; i < activeBuckets.length; i++) {
        final PlayableTrack head = activeBuckets[i].first;
        if (!_sharesArtistOrAlbum(prev, head)) {
          cleanIndices.add(i);
        }
      }

      final List<int> choices = cleanIndices.isNotEmpty
          ? cleanIndices
          : List<int>.generate(activeBuckets.length, (int i) => i);
      final int chosenBucketIdx = _weightedBucketIndex(choices, activeBuckets);

      final PlayableTrack nextTrack = activeBuckets[chosenBucketIdx].removeAt(
        0,
      );
      if (activeBuckets[chosenBucketIdx].isEmpty) {
        activeBuckets.removeAt(chosenBucketIdx);
      }
      result.add(nextTrack);
      prev = nextTrack;
    }

    list
      ..clear()
      ..addAll(result);
  }

  int _weightedBucketIndex(
    List<int> indices,
    List<List<PlayableTrack>> buckets,
  ) {
    final List<double> weights = <double>[];
    double total = 0;
    for (final int index in indices) {
      final int plays = buckets[index].first.playCount.clamp(0, 1000000);
      final double weight = 1 / (1 + log(1 + plays) * 0.22);
      weights.add(weight);
      total += weight;
    }
    double draw = _random.nextDouble() * total;
    for (int i = 0; i < indices.length; i++) {
      draw -= weights[i];
      if (draw <= 0) return indices[i];
    }
    return indices.last;
  }

  String _trackHistoryKey(PlayableTrack track) {
    final String cleanTitle = track.title.toLowerCase().trim();
    final String cleanArtist = _artistKey(track) ?? '';
    return '${track.remoteFileId}::$cleanTitle::$cleanArtist';
  }

  void _shuffleBucketList(List<List<PlayableTrack>> list) {
    for (int i = list.length - 1; i > 0; i--) {
      final int j = _random.nextInt(i + 1);
      final List<PlayableTrack> tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
  }

  bool _sharesArtistOrAlbum(PlayableTrack? a, PlayableTrack b) {
    if (a == null) {
      return false;
    }
    final String? artistA = _artistKey(a);
    final String? artistB = _artistKey(b);
    if (artistA != null && artistB != null && artistA == artistB) {
      return true;
    }
    final String? albumA = _albumKey(a);
    final String? albumB = _albumKey(b);
    if (albumA != null && albumB != null && albumA == albumB) {
      return true;
    }
    return false;
  }

  String? _artistKey(PlayableTrack track) {
    final String clean = (track.artist ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'\s*-\s*topic$'), '')
        .split(',')
        .first
        .trim();
    return clean.isEmpty ? null : clean;
  }

  String? _albumKey(PlayableTrack track) {
    final String clean = (track.album ?? '').toLowerCase().trim();
    return clean.isEmpty ? null : clean;
  }

  void _fisherYatesShuffle(List<PlayableTrack> list) {
    for (int i = list.length - 1; i > 0; i--) {
      final int j = _random.nextInt(i + 1);
      final PlayableTrack tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
  }

  int _indexOfTrack(List<PlayableTrack> list, PlayableTrack target) {
    for (int i = 0; i < list.length; i++) {
      if (identical(list[i], target)) {
        return i;
      }
    }
    return list.indexOf(target);
  }
}
