// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

/// Platform-independent playback processing states.
enum FluteProcessingState {
  idle,
  loading,
  buffering,
  ready,
  completed,
  error,
}

/// Categories used for playback recovery and user messages.
enum PlaybackFailureKind { network, expiredOrRestricted, unavailable, source }

/// Typed playback error raised by [AudioPlayerAdapter].
class AudioPlayerError implements Exception {
  /// Creates an [AudioPlayerError].
  const AudioPlayerError({required this.message, this.code, this.cause});

  final int? code;
  final String message;
  final Object? cause;

  /// HTTP status reported by the player, when available.
  int? get httpStatus {
    if (code != null && code! >= 400 && code! <= 599) return code;
    final String combined = cause == null ? message : '$message $cause';
    final RegExpMatch? match = RegExp(
      r'(?:http(?:/\d(?:\.\d)?)?\s*|response\s+code\s*[:=]?\s*|status(?:\s+code)?\s*[:=]?\s*)([45]\d\d)\b',
      caseSensitive: false,
    ).firstMatch(combined);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// A 401 or 403 can mean an expired stream or a restricted upload.
  PlaybackFailureKind get failureKind {
    final String detail =
        '${message.toLowerCase()} ${cause.toString().toLowerCase()}';
    if (detail.contains('private video') ||
        detail.contains('video unavailable') ||
        detail.contains('video is unavailable') ||
        detail.contains('age restricted') ||
        detail.contains('region restricted')) {
      return PlaybackFailureKind.unavailable;
    }
    final int? status = httpStatus;
    if (status == 429 || (status != null && status >= 500) || isNetworkError) {
      return PlaybackFailureKind.network;
    }
    if (status == 401 || status == 403 || isAuthError) {
      return PlaybackFailureKind.expiredOrRestricted;
    }
    if (status == 404 || status == 410 || isMissingFileError) {
      return PlaybackFailureKind.unavailable;
    }
    return PlaybackFailureKind.source;
  }

  /// Heuristic check for expired OAuth token / HTTP 401 or 403 stream errors.
  bool get isAuthError {
    if (code == 401 || code == 403) {
      return true;
    }
    final String lower = message.toLowerCase();
    return lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('unauthorized') ||
        lower.contains('forbidden') ||
        lower.contains('invalid response code: 401') ||
        lower.contains('invalid response code: 403');
  }

  /// Heuristic check for transient ExoPlayer / AVPlayer source loading errors.
  bool get isSourceError {
    final String lower = message.toLowerCase();
    return lower.contains('source error') ||
        lower.contains('playerexception') ||
        lower.contains('failed to load audio source') ||
        lower.contains('behindlivewindow') ||
        lower.contains('unexpected loader') ||
        lower.contains('unrecognizedinputformat');
  }

  /// Heuristic check for deleted/trashed remote file or 404/410 responses.
  bool get isMissingFileError {
    if (code == 404 || code == 410) {
      return true;
    }
    final String lower = message.toLowerCase();
    return lower.contains('404') ||
        lower.contains('410') ||
        lower.contains('not found') ||
        lower.contains('file_not_found') ||
        lower.contains('file_trashed') ||
        lower.contains('folder_isolation_violation') ||
        lower.contains('outside the isolated') ||
        lower.contains('in trash');
  }

  /// Heuristic check for transient network / handoff failures (Wi-Fi <-> 5G).
  bool get isNetworkError {
    if (isAuthError || isMissingFileError) {
      return false;
    }
    final String lower =
        '${message.toLowerCase()} ${cause.toString().toLowerCase()}';
    return lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('network') ||
        lower.contains('unreachable') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection reset') ||
        lower.contains('connection closed') ||
        lower.contains('connection refused') ||
        lower.contains('broken pipe') ||
        lower.contains('httpexception');
  }

  @override
  String toString() =>
      'AudioPlayerError(code: $code, message: $message, cause: $cause)';
}

/// Abstraction over `just_audio` [AudioPlayer] so [FluteAudioHandler] can
/// stream 100% online while remaining unit-testable without native channels.
abstract interface class AudioPlayerAdapter {
  Stream<FluteProcessingState> get processingStateStream;
  Stream<bool> get playingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get bufferedPositionStream;
  Stream<Duration?> get durationStream;
  Stream<AudioPlayerError> get errorStream;

  Duration get position;
  Duration get bufferedPosition;
  Duration? get duration;
  bool get playing;
  double get speed;
  FluteProcessingState get processingState;

  /// Loads a 100% online [AudioSource.uri] or in-memory [StreamAudioSource]
  /// (never caching audio files on disk).
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);
  Future<void> dispose();
}

/// Optional extended capabilities exposed by platform players (such as `just_audio`
/// on Android/iOS) without breaking lightweight test stubs.
abstract interface class AdvancedAudioPlayerAdapter
    implements AudioPlayerAdapter {
  /// Exposes the native Android `audioSessionId` for volume normalization hooks.
  int? get androidAudioSessionId;

  /// Enables or disables automatic silence skipping across tracks.
  Future<void> setSkipSilenceEnabled(bool enabled);
}

/// Optional Android loudness processing capability for production players.
abstract interface class VolumeLevelingAudioPlayerAdapter
    implements AudioPlayerAdapter {
  /// Enables or disables gentle Android loudness leveling.
  Future<void> setVolumeLevelingEnabled(bool enabled);
}

/// RAM-only progressive byte cache for the currently active streamed track.
/// It warms the track from byte zero, serves cached seeks directly, and falls
/// back to the provider's range loader beyond the cached frontier.
class ProgressiveRamAudioSource {
  ProgressiveRamAudioSource({
    required Stream<List<int>> Function(int start, int end) byteStreamFactory,
    this.contentLength,
    this.maxBytes = 12 * 1024 * 1024,
  }) : _networkFactory = byteStreamFactory;

  final Stream<List<int>> Function(int start, int end) _networkFactory;
  final int? contentLength;
  int maxBytes;
  final List<int> _bytes = <int>[];
  final Set<StreamSubscription<List<int>>> _activeSubscriptions =
      <StreamSubscription<List<int>>>{};
  bool _disposed = false;
  bool _prefetchStarted = false;
  Completer<void>? _prefetchCompleter;

  int get bufferedBytes => _bytes.length;

  /// Promotes a small upcoming-track warmup to the active-track RAM budget.
  /// The already buffered prefix stays in memory and the remaining range is
  /// fetched progressively without writing audio to disk.
  void expandActiveBuffer(int byteLimit) {
    if (_disposed || byteLimit <= maxBytes) return;
    maxBytes = byteLimit;
    if (_prefetchStarted && _bytes.length < maxBytes) {
      unawaited(_prefetchRemaining());
    }
  }

  Future<void> _prefetchRemaining() async {
    if (_disposed || _bytes.length >= maxBytes) return;
    final int start = _bytes.length;
    final int end = math.min(maxBytes, contentLength ?? maxBytes);
    StreamSubscription<List<int>>? subscription;
    try {
      subscription = _networkFactory(start, end).listen(
        (List<int> chunk) {
          _appendAt(_bytes.length, chunk);
          if (_bytes.length >= end) unawaited(subscription?.cancel());
        },
        onError: (Object _, StackTrace _) {},
        onDone: () => _activeSubscriptions.remove(subscription),
      );
      _activeSubscriptions.add(subscription);
    } catch (_) {
      await subscription?.cancel();
    }
  }

  Stream<List<int>> read(int start, int end) {
    if (_disposed) return const Stream<List<int>>.empty();
    final int safeStart = start.clamp(0, contentLength ?? maxBytes);
    final int safeEnd = end.clamp(safeStart, contentLength ?? maxBytes);
    if (!_disposed && safeEnd <= _bytes.length) {
      final Uint8List copy = Uint8List.fromList(
        _bytes.sublist(safeStart, safeEnd),
      );
      return Stream<List<int>>.value(copy);
    }
    return _readWithCachedPrefix(safeStart, safeEnd);
  }

  /// Probes only the first network packet before attaching the RAM proxy. A
  /// slow or invalid range response lets the handler use native `AudioSource.uri`.
  Future<bool> prepareFirstByte({
    Duration timeout = const Duration(milliseconds: 1800),
  }) async {
    if (_disposed || contentLength == null || maxBytes <= 0) return false;
    if (_bytes.isNotEmpty) return true;
    final Completer<bool> firstByte = Completer<bool>();
    StreamSubscription<List<int>>? subscription;
    try {
      final int end = math.min(math.min(maxBytes, contentLength!), 64 * 1024);
      subscription = _networkFactory(0, end).listen(
        (List<int> chunk) {
          if (_disposed || chunk.isEmpty || firstByte.isCompleted) return;
          _appendAt(_bytes.length, chunk);
          firstByte.complete(_bytes.isNotEmpty);
          unawaited(subscription?.cancel());
        },
        onError: (Object _, StackTrace _) {
          if (!firstByte.isCompleted) firstByte.complete(false);
        },
        onDone: () {
          if (!firstByte.isCompleted) firstByte.complete(false);
        },
        cancelOnError: true,
      );
      _activeSubscriptions.add(subscription);
      return await firstByte.future.timeout(timeout, onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      if (subscription != null) {
        _activeSubscriptions.remove(subscription);
        await subscription.cancel();
      }
    }
  }

  Stream<List<int>> _readWithCachedPrefix(int start, int end) async* {
    int networkStart = start;
    final int prefixEnd = math.min(end, _bytes.length);
    if (networkStart < prefixEnd) {
      yield Uint8List.fromList(_bytes.sublist(networkStart, prefixEnd));
      networkStart = prefixEnd;
    }
    if (networkStart < end && !_disposed) {
      yield* _readNetworkAndCache(networkStart, end);
    }
  }

  /// Begins a bounded, background RAM warm-up. It never touches the filesystem.
  Future<void> prefetch() async {
    if (_disposed || _prefetchStarted || maxBytes <= 0) return;
    _prefetchStarted = true;
    final int start = _bytes.length;
    final int end = math.min(maxBytes, contentLength ?? maxBytes);
    if (start >= end) return;
    final Completer<void> completed = Completer<void>();
    _prefetchCompleter = completed;
    StreamSubscription<List<int>>? subscription;
    try {
      subscription = _networkFactory(start, end).listen(
        (List<int> chunk) {
          _appendAt(_bytes.length, chunk);
          if (_bytes.length >= end) {
            if (!completed.isCompleted) completed.complete();
            unawaited(subscription?.cancel());
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completed.isCompleted) {
            completed.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!completed.isCompleted) completed.complete();
        },
        cancelOnError: true,
      );
      _activeSubscriptions.add(subscription);
      await completed.future;
    } catch (_) {
      // Playback remains on the live range stream if the optional warm-up fails.
    } finally {
      if (identical(_prefetchCompleter, completed)) {
        _prefetchCompleter = null;
      }
      if (subscription != null) {
        _activeSubscriptions.remove(subscription);
        await subscription.cancel();
      }
    }
  }

  Stream<List<int>> _readNetworkAndCache(int start, int end) async* {
    int cursor = start;
    final Stream<List<int>> networkStream = _networkFactory(start, end);
    final StreamController<List<int>> controller =
        StreamController<List<int>>();
    StreamSubscription<List<int>>? subscription;
    controller.onListen = () {
      subscription = networkStream.listen(
        (List<int> chunk) {
          if (!_disposed && cursor == _bytes.length) _appendAt(cursor, chunk);
          cursor += chunk.length;
          controller.add(chunk);
        },
        onError: controller.addError,
        onDone: controller.close,
        cancelOnError: true,
      );
      _activeSubscriptions.add(subscription!);
    };
    controller.onCancel = () async {
      if (subscription != null) {
        _activeSubscriptions.remove(subscription);
        await subscription!.cancel();
      }
    };
    try {
      await for (final List<int> chunk in controller.stream) {
        yield chunk;
      }
    } finally {
      await controller.close();
      if (subscription != null) {
        _activeSubscriptions.remove(subscription);
        await subscription!.cancel();
      }
    }
  }

  void _appendAt(int offset, List<int> chunk) {
    if (_disposed || offset > _bytes.length || _bytes.length >= maxBytes) {
      return;
    }
    final int count = math.min(chunk.length, maxBytes - _bytes.length);
    if (count > 0) {
      _bytes.addAll(chunk.take(count));
    }
  }

  /// Zeroes and releases the active track's cached bytes immediately.
  void dispose() {
    _disposed = true;
    final Completer<void>? prefetchCompleter = _prefetchCompleter;
    if (prefetchCompleter != null && !prefetchCompleter.isCompleted) {
      prefetchCompleter.complete();
    }
    for (final StreamSubscription<List<int>> subscription
        in _activeSubscriptions.toList(growable: false)) {
      unawaited(subscription.cancel());
    }
    _activeSubscriptions.clear();
    for (int i = 0; i < _bytes.length; i++) {
      _bytes[i] = 0;
    }
    _bytes.clear();
  }
}

/// Pure in-memory `just_audio` [StreamAudioSource] serving `&range=` chunks
/// directly to ExoPlayer/AVPlayer without writing audio bytes to local storage.
class _FluteByteStreamAudioSource extends StreamAudioSource {
  _FluteByteStreamAudioSource({
    required this._byteStreamFactory,
    required this._contentType,
    this._sourceLength,
    super.tag,
  });

  static const int _openRangeFallbackWindow = 8 * 1024 * 1024;

  final Stream<List<int>> Function(int start, int end) _byteStreamFactory;
  final String _contentType;
  final int? _sourceLength;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final int offset = start ?? 0;
    final int? total = _sourceLength;

    if (total != null) {
      final int clampedStart = offset.clamp(0, total);
      final int resolvedEnd = end == null
          ? total
          : end.clamp(clampedStart, total);
      final int chunkLength = resolvedEnd - clampedStart;
      return StreamAudioResponse(
        rangeRequestsSupported: true,
        sourceLength: total,
        contentLength: chunkLength,
        offset: clampedStart,
        contentType: _contentType,
        stream: chunkLength <= 0
            ? const Stream<List<int>>.empty()
            : _byteStreamFactory(clampedStart, resolvedEnd),
      );
    }

    final int fallbackEnd = end ?? (offset + _openRangeFallbackWindow);
    return StreamAudioResponse(
      rangeRequestsSupported: false,
      sourceLength: null,
      contentLength: null,
      offset: null,
      contentType: _contentType,
      stream: fallbackEnd <= offset
          ? const Stream<List<int>>.empty()
          : _byteStreamFactory(offset, fallbackEnd),
    );
  }
}

/// Production [AudioPlayerAdapter] backed by `just_audio` [AudioPlayer] with
/// bounded RAM pre-buffering and play/pause volume ramps.
class JustAudioPlayerAdapter
    implements AdvancedAudioPlayerAdapter, VolumeLevelingAudioPlayerAdapter {
  /// Creates a [JustAudioPlayerAdapter].
  JustAudioPlayerAdapter({
    AudioPlayer? player,
    this.fadeDuration = const Duration(milliseconds: 250),
    this.sourceLoadTimeout = const Duration(seconds: 6),
  }) : _loudnessEnhancer = AndroidLoudnessEnhancer() {
    _player =
        player ??
        AudioPlayer(
          useProxyForRequestHeaders: false,
          audioPipeline: AudioPipeline(
            androidAudioEffects: <AndroidAudioEffect>[_loudnessEnhancer],
          ),
          audioLoadConfiguration: const AudioLoadConfiguration(
            androidLoadControl: AndroidLoadControl(
              minBufferDuration: Duration(seconds: 8),
              maxBufferDuration: Duration(seconds: 30),
              bufferForPlaybackDuration: Duration(milliseconds: 350),
              bufferForPlaybackAfterRebufferDuration: Duration(
                milliseconds: 750,
              ),
              prioritizeTimeOverSizeThresholds: true,
            ),
          ),
        );
  }

  static const int _fadeSteps = 10;

  late final AudioPlayer _player;
  final AndroidLoudnessEnhancer _loudnessEnhancer;
  final Duration fadeDuration;
  final Duration sourceLoadTimeout;

  double _targetVolume = 1.0;
  int _fadeToken = 0;

  @override
  Stream<FluteProcessingState> get processingStateStream =>
      _player.processingStateStream.map(_mapProcessingState);

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration> get bufferedPositionStream => _player.bufferedPositionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<AudioPlayerError> get errorStream => _player.errorStream.map((
    PlayerException error,
  ) {
    final String detail =
        'Audio playback error (code ${error.code}): ${error.message ?? 'Unknown error'}';
    debugPrint('JustAudioPlayerAdapter errorStream: $detail');
    return AudioPlayerError(code: error.code, message: detail, cause: error);
  });

  @override
  Duration get position => _player.position;

  @override
  Duration get bufferedPosition => _player.bufferedPosition;

  @override
  Duration? get duration => _player.duration;

  @override
  bool get playing => _player.playing;

  @override
  double get speed => _player.speed;

  @override
  FluteProcessingState get processingState =>
      _mapProcessingState(_player.processingState);

  @override
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  }) async {
    try {
      final AudioSource source = byteStreamFactory != null
          ? _FluteByteStreamAudioSource(
              byteStreamFactory: byteStreamFactory,
              sourceLength: contentLength,
              contentType: contentType ?? 'audio/mp4',
              tag: tag,
            )
          : AudioSource.uri(
              uri,
              headers: uri.scheme == 'file'
                  ? const <String, String>{}
                  : headers,
              tag: tag,
            );
      final Duration? duration = await _player
          .setAudioSource(source, initialPosition: initialPosition)
          .timeout(
            sourceLoadTimeout,
            onTimeout: () async {
              // Interrupt the native load before the next source is installed.
              try {
                await _player.stop().timeout(const Duration(seconds: 2));
              } catch (_) {}
              throw TimeoutException(
                'Audio source load timed out',
                sourceLoadTimeout,
              );
            },
          );
      return duration;
    } on PlayerException catch (error) {
      final String detail =
          'PlayerException(${error.code}): ${error.message ?? 'Failed to load audio source'}';
      debugPrint('JustAudioPlayerAdapter $detail');
      throw AudioPlayerError(code: error.code, message: detail, cause: error);
    } on PlayerInterruptedException catch (error) {
      final String detail =
          'PlayerInterruptedException: ${error.message ?? 'Audio load interrupted'}';
      debugPrint('JustAudioPlayerAdapter $detail');
      throw AudioPlayerError(message: detail, cause: error);
    } on PlatformException catch (error) {
      final String detail =
          'PlatformException(${error.code}): ${error.message ?? error.details ?? 'Platform playback error'}';
      debugPrint('JustAudioPlayerAdapter $detail');
      throw AudioPlayerError(
        code: int.tryParse(error.code),
        message: detail,
        cause: error,
      );
    } catch (error) {
      final String detail = 'Unexpected playback load error: $error';
      debugPrint('JustAudioPlayerAdapter $detail');
      throw AudioPlayerError(message: detail, cause: error);
    }
  }

  @override
  Future<void> play() async {
    ++_fadeToken;
    // just_audio's play future completes when playback ends or pauses.
    // Never hold the handler's operation queue open for that future.
    unawaited(
      _player.play().catchError((Object error) {
        debugPrint('Audio playback failed: ${error.runtimeType}');
      }),
    );
  }

  @override
  Future<void> pause() async {
    final int token = ++_fadeToken;
    if (_player.playing && fadeDuration > Duration.zero) {
      await _rampVolume(from: _targetVolume, to: 0.0, token: token);
      if (token != _fadeToken) {
        return;
      }
    }
    await _player.pause();
    if (token == _fadeToken) {
      await _player.setVolume(_targetVolume);
    }
  }

  @override
  Future<void> stop() async {
    _fadeToken += 1;
    await _player.stop();
    await _player.setVolume(_targetVolume);
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> setVolume(double volume) async {
    _fadeToken += 1;
    _targetVolume = volume.clamp(0.0, 1.0);
    await _player.setVolume(_targetVolume);
  }

  @override
  int? get androidAudioSessionId => _player.androidAudioSessionId;

  @override
  Future<void> setSkipSilenceEnabled(bool enabled) =>
      _player.setSkipSilenceEnabled(enabled);

  @override
  Future<void> setVolumeLevelingEnabled(bool enabled) async {
    try {
      if (enabled) {
        await _loudnessEnhancer.setTargetGain(0.22);
      }
      await _loudnessEnhancer.setEnabled(enabled);
    } catch (error) {
      debugPrint('Android loudness leveling unavailable: $error');
    }
  }

  @override
  Future<void> dispose() async {
    _fadeToken += 1;
    await _player.dispose();
  }

  Future<void> _rampVolume({
    required double from,
    required double to,
    required int token,
  }) async {
    final int stepDelayMs = math.max(
      1,
      fadeDuration.inMilliseconds ~/ _fadeSteps,
    );
    for (int i = 1; i <= _fadeSteps; i++) {
      await Future<void>.delayed(Duration(milliseconds: stepDelayMs));
      if (token != _fadeToken) {
        return;
      }
      final double t = i / _fadeSteps;
      // Smooth ease-in-out curve for imperceptible click-free transitions.
      final double eased = t < 0.5
          ? 2 * t * t
          : 1 - math.pow(-2 * t + 2, 2) / 2;
      final double v = (from + (to - from) * eased).clamp(0.0, 1.0);
      await _player.setVolume(v);
    }
  }

  FluteProcessingState _mapProcessingState(ProcessingState state) {
    return switch (state) {
      ProcessingState.idle => FluteProcessingState.idle,
      ProcessingState.loading => FluteProcessingState.loading,
      ProcessingState.buffering => FluteProcessingState.buffering,
      ProcessingState.ready => FluteProcessingState.ready,
      ProcessingState.completed => FluteProcessingState.completed,
    };
  }
}
