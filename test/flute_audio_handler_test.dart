import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/playback_snapshot.dart';
import 'package:flute/audio/queue_manager.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/core/security/secure_storage_service.dart';
import 'package:flute/online_music/online_music_models.dart';
import 'package:flute/stream_links/stream_link_models.dart';

class _LoadCall {
  const _LoadCall({
    required this.uri,
    required this.headers,
    required this.initialPosition,
    this.tag,
    this.byteStreamFactory,
    this.contentLength,
    this.contentType,
  });

  final Uri uri;
  final Map<String, String> headers;
  final Duration? initialPosition;
  final Object? tag;
  final Stream<List<int>> Function(int start, int end)? byteStreamFactory;
  final int? contentLength;
  final String? contentType;
}

class _FakePlayerAdapter implements AudioPlayerAdapter {
  final StreamController<FluteProcessingState> _processingCtrl =
      StreamController<FluteProcessingState>.broadcast();
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _bufferedCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durationCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<AudioPlayerError> _errorCtrl =
      StreamController<AudioPlayerError>.broadcast();

  final List<_LoadCall> loadCalls = <_LoadCall>[];
  final List<Duration> seekCalls = <Duration>[];
  final List<double> speedCalls = <double>[];
  AudioPlayerError? errorToThrowOnNextLoad;
  AudioPlayerError? persistentLoadError;
  final Map<String, AudioPlayerError> loadErrorsByPath =
      <String, AudioPlayerError>{};
  final Map<String, Duration> durationsByPath = <String, Duration>{};
  int playCalls = 0;
  int stopCalls = 0;

  Duration _position = Duration.zero;
  final Duration _buffered = Duration.zero;
  Duration _duration = const Duration(seconds: 60);
  bool _playing = false;
  double _speed = 1.0;
  FluteProcessingState _processingState = FluteProcessingState.idle;

  @override
  Stream<FluteProcessingState> get processingStateStream =>
      _processingCtrl.stream;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;

  @override
  Stream<Duration> get bufferedPositionStream => _bufferedCtrl.stream;

  @override
  Stream<Duration?> get durationStream => _durationCtrl.stream;

  @override
  Stream<AudioPlayerError> get errorStream => _errorCtrl.stream;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _buffered;

  @override
  Duration? get duration => _duration;

  @override
  bool get playing => _playing;

  @override
  double get speed => _speed;

  @override
  FluteProcessingState get processingState => _processingState;

  void emitPosition(Duration pos) {
    _position = pos;
    _positionCtrl.add(pos);
  }

  void emitProcessingState(FluteProcessingState state) {
    _processingState = state;
    _processingCtrl.add(state);
  }

  void emitCompleted() {
    _playing = false;
    _playingCtrl.add(false);
    _processingState = FluteProcessingState.completed;
    _processingCtrl.add(FluteProcessingState.completed);
  }

  void emitError(AudioPlayerError error) {
    _errorCtrl.add(error);
  }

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
    loadCalls.add(
      _LoadCall(
        uri: uri,
        headers: headers,
        initialPosition: initialPosition,
        tag: tag,
        byteStreamFactory: byteStreamFactory,
        contentLength: contentLength,
        contentType: contentType,
      ),
    );
    if (errorToThrowOnNextLoad != null) {
      final AudioPlayerError error = errorToThrowOnNextLoad!;
      errorToThrowOnNextLoad = null;
      throw error;
    }
    if (persistentLoadError != null) {
      throw persistentLoadError!;
    }
    final AudioPlayerError? pathError = loadErrorsByPath[uri.path];
    if (pathError != null) throw pathError;
    _position = initialPosition ?? Duration.zero;
    _processingState = FluteProcessingState.ready;
    _processingCtrl.add(_processingState);
    _durationCtrl.add(_duration);
    return durationsByPath[uri.path] ?? _duration;
  }

  @override
  Future<void> play() async {
    playCalls++;
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    stopCalls += 1;
    _playing = false;
    _position = Duration.zero;
    _processingState = FluteProcessingState.idle;
    _playingCtrl.add(false);
    _processingCtrl.add(_processingState);
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    _position = position;
    if (_processingState == FluteProcessingState.completed) {
      _processingState = FluteProcessingState.ready;
      _processingCtrl.add(_processingState);
    }
    _positionCtrl.add(position);
  }

  final List<double> volumeCalls = <double>[];
  double _volume = 1.0;

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    volumeCalls.add(volume);
  }

  double get volume => _volume;

  @override
  Future<void> setSpeed(double speed) async {
    speedCalls.add(speed);
    _speed = speed;
  }

  @override
  Future<void> dispose() async {
    await _processingCtrl.close();
    await _playingCtrl.close();
    await _positionCtrl.close();
    await _bufferedCtrl.close();
    await _durationCtrl.close();
    await _errorCtrl.close();
  }
}

class _FakeStreamResolver
    implements StreamSourceResolver, VerifiedFallbackStreamResolver {
  int tokenCounter = 0;
  final List<({int trackId, bool forceRefresh, int retryStep})>
  resolutionCalls = <({int trackId, bool forceRefresh, int retryStep})>[];
  final List<String> resolvedFileIds = <String>[];
  final List<String> resolvedYouTubeUrls = <String>[];
  final Set<String> missingFileIds = <String>{};
  final Set<String> unavailableYouTubeUrls = <String>{};

  final Map<String, PlayableTrack?> crossProviderFallbacks =
      <String, PlayableTrack?>{};
  final Map<String, Future<CloudStreamSource> Function()> customTrackStreams =
      <String, Future<CloudStreamSource> Function()>{};
  final Map<String, Future<CloudStreamSource> Function(int step)>
  customTrackStreamsWithStep =
      <String, Future<CloudStreamSource> Function(int step)>{};
  List<PlayableTrack> verifiedFallbacks = <PlayableTrack>[];
  final List<String> fallbackSearches = <String>[];
  final List<String> resolvedTrackSources = <String>[];

  @override
  Future<List<PlayableTrack>> findVerifiedFallbackTracks(
    PlayableTrack track,
  ) async {
    fallbackSearches.add(track.playbackKey);
    return verifiedFallbacks;
  }

  @override
  Future<PlayableTrack?> findCrossProviderFallback(PlayableTrack track) async {
    return crossProviderFallbacks[track.remoteFileId];
  }

  @override
  Future<CloudStreamSource> resolveStreamSource({
    required CloudProviderType cloudType,
    required String remoteFileId,
  }) async {
    if (missingFileIds.contains(remoteFileId)) {
      throw CloudStorageException(
        'File "$remoteFileId" is in trash.',
        code: 'file_trashed',
      );
    }
    tokenCounter += 1;
    resolvedFileIds.add(remoteFileId);
    return CloudStreamSource(
      streamUri: Uri.parse(
        'https://www.googleapis.com/drive/v3/files/$remoteFileId?alt=media',
      ),
      headers: <String, String>{'Authorization': 'Bearer token-$tokenCounter'},
    );
  }

  @override
  Future<CloudStreamSource> resolveTrackStream(
    PlayableTrack track, {
    bool forceRefresh = false,
    int retryStep = 0,
  }) async {
    resolutionCalls.add((
      trackId: track.trackId,
      forceRefresh: forceRefresh,
      retryStep: retryStep,
    ));
    resolvedTrackSources.add(track.remoteFileId);
    final Future<CloudStreamSource> Function(int step)? customWithStep =
        customTrackStreamsWithStep[track.remoteFileId];
    if (customWithStep != null) return customWithStep(retryStep);
    final Future<CloudStreamSource> Function()? custom =
        customTrackStreams[track.remoteFileId];
    if (custom != null) return custom();
    if (track.sourceType == TrackSourceTypes.online) {
      final List<String> bitrates = <String>['320', '160', '96', '48'];
      if (retryStep >= bitrates.length) {
        throw const OnlineMusicException(
          'No lower bitrate fallbacks remaining.',
          code: 'online_fallbacks_exhausted',
        );
      }
      tokenCounter += 1;
      resolvedFileIds.add('${track.remoteFileId}:step$retryStep');
      return CloudStreamSource(
        streamUri: Uri.parse(
          'https://aac.saavncdn.com/${track.remoteFileId}_${bitrates[retryStep]}.mp4',
        ),
        contentType: 'audio/mp4',
      );
    }
    if (track.sourceType == TrackSourceTypes.youtube) {
      final String sourceUrl = track.sourceUrl ?? '';
      if (unavailableYouTubeUrls.contains(sourceUrl)) {
        throw const StreamLinkException(
          'YouTube video is unavailable.',
          code: 'video_unavailable',
          isUnavailable: true,
        );
      }
      tokenCounter += 1;
      resolvedYouTubeUrls.add(sourceUrl);
      return CloudStreamSource(
        streamUri: Uri.parse(
          'https://rr1---sn.googlevideo.com/videoplayback?id=${track.remoteFileId}&n=$tokenCounter',
        ),
        headers: const <String, String>{'User-Agent': 'FluteTest'},
        byteStreamFactory: (int start, int end) =>
            Stream<List<int>>.value(List<int>.filled(end - start, 1)),
        contentLength: 4096,
        contentType: 'audio/mp4',
      );
    }
    return resolveStreamSource(
      cloudType: track.cloudType,
      remoteFileId: track.remoteFileId,
    );
  }
}

PlayableTrack _track(int id) {
  return PlayableTrack(
    trackId: id,
    cloudType: CloudProviderType.googleDrive,
    remoteFileId: 'drive-file-$id',
    title: 'Song $id',
    artist: 'Artist $id',
    durationMs: 60000,
  );
}

PlayableTrack _onlineTrack(int id) => PlayableTrack(
  trackId: id,
  cloudType: CloudProviderType.googleDrive,
  remoteFileId: 'online-$id',
  title: 'Online $id',
  sourceType: TrackSourceTypes.online,
  sourceProvider: OnlineSourceProviders.jiosaavn,
);

PlayableTrack _matchTrack({
  required String source,
  required String provider,
  String title = 'Aurora Nights',
  String? artist = 'Synth Duo',
  int? durationMs = 180000,
}) => PlayableTrack(
  trackId: 700,
  cloudType: CloudProviderType.googleDrive,
  remoteFileId: 'online:$provider:$source',
  title: title,
  artist: artist,
  durationMs: durationMs,
  sourceType: TrackSourceTypes.online,
  sourceProvider: provider,
  sourceUrl: 'descriptor-$source',
  artworkUrl: 'https://example.test/$source.jpg',
);

void main() {
  late _FakePlayerAdapter player;
  late _FakeStreamResolver resolver;
  late FluteAudioHandler handler;

  setUp(() {
    player = _FakePlayerAdapter();
    resolver = _FakeStreamResolver();
    handler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: player,
      queueManager: QueueManager(),
    );
  });

  tearDown(() async {
    await handler.dispose();
  });

  test(
    'queue context stays attached and MediaBrowser exposes categories',
    () async {
      await handler.playTracks(
        <PlayableTrack>[_track(9001)],
        queueContextId: 'playlist:41',
        isUserSelectedTrack: true,
      );

      expect(handler.currentSnapshot.activeQueueContextId, 'playlist:41');
      final List<MediaItem> categories = await handler.getChildren('root');
      expect(categories.map((MediaItem item) => item.id), <String>[
        'favorites',
        'playlists',
      ]);
      expect(
        categories.every((MediaItem item) => item.playable == false),
        isTrue,
      );
      expect(await handler.getChildren('favorites'), hasLength(1));
      expect(await handler.getChildren('playlists'), hasLength(1));
    },
  );

  test('a failed single user-selected song halts without advancing, while multi-track playlists auto-skip dead songs', () async {
    final PlayableTrack selected = _onlineTrack(9002);
    final PlayableTrack next = _onlineTrack(9003);
    player.persistentLoadError = const AudioPlayerError(
      message: 'Source error',
    );

    await handler.playTracks(
      <PlayableTrack>[selected],
      queueContextId: 'search',
      isUserSelectedTrack: true,
    );

    expect(
      handler.currentSnapshot.currentTrack?.remoteFileId,
      selected.remoteFileId,
    );
    expect(handler.currentSnapshot.currentIndex, 0);
    expect(handler.currentSnapshot.activeQueueContextId, 'search');
    expect(handler.currentSnapshot.processingState, FluteProcessingState.error);
    expect(
      resolver.resolvedFileIds.every(
        (String id) => id.startsWith(selected.remoteFileId),
      ),
      isTrue,
    );

    // Multi-track playlist (`queue.length > 1`) skips dead song and plays next.
    player.persistentLoadError = null;
    player.loadErrorsByPath['/${selected.remoteFileId}'] =
        const AudioPlayerError(message: 'Source error');
    resolver.customTrackStreams[selected.remoteFileId] = () async =>
        CloudStreamSource(
          streamUri: Uri.https('example.test', '/${selected.remoteFileId}'),
        );
    resolver.customTrackStreams[next.remoteFileId] = () async =>
        CloudStreamSource(
          streamUri: Uri.https('example.test', '/${next.remoteFileId}'),
        );

    await handler.playTracks(
      <PlayableTrack>[selected, next],
      queueContextId: 'playlist:42',
      isUserSelectedTrack: true,
      seedRelatedRadio: false,
    );

    expect(
      handler.currentSnapshot.currentTrack?.remoteFileId,
      next.remoteFileId,
    );
    expect(handler.currentSnapshot.isPlaying, isTrue);
    expect(handler.currentSnapshot.noticeMessage, 'Skipped unavailable song');
  });

  test(
    'streams online with authenticated headers and never caches locally',
    () async {
      final PlayableTrack t1 = _track(1);
      await handler.playTracks(<PlayableTrack>[t1]);

      expect(player.loadCalls.length, 1);
      expect(
        player.loadCalls.single.uri.toString(),
        'https://www.googleapis.com/drive/v3/files/drive-file-1?alt=media',
      );
      expect(
        player.loadCalls.single.headers['Authorization'],
        'Bearer token-1',
      );
      expect(handler.currentSnapshot.isPlaying, isTrue);
      expect(handler.currentSnapshot.currentTrack, t1);
    },
  );

  test('slow RAM proxy switches to the direct native stream URI', () async {
    final PlayableTrack track = _onlineTrack(900);
    resolver.customTrackStreams[track.remoteFileId] = () async =>
        CloudStreamSource(
          streamUri: Uri.parse('https://cdn.example/studio.mp4'),
          contentLength: 4096,
          contentType: 'audio/mp4',
          byteStreamFactory: (int start, int end) => Stream<List<int>>.periodic(
            const Duration(seconds: 2),
            (_) => <int>[1],
          ).take(1),
        );

    await handler.playTracks(<PlayableTrack>[track]);

    expect(player.loadCalls, hasLength(1));
    expect(
      player.loadCalls.single.uri,
      Uri.parse('https://cdn.example/studio.mp4'),
    );
    expect(player.loadCalls.single.byteStreamFactory, isNull);
  });

  test(
    'rapid track switches stop first and discard stale source resolutions',
    () async {
      final PlayableTrack songA = _track(1);
      final PlayableTrack songB = _track(2);
      final PlayableTrack songC = _track(3);
      await handler.playTracks(<PlayableTrack>[songA]);
      expect(player.playing, isTrue);

      final Completer<CloudStreamSource> delayedB =
          Completer<CloudStreamSource>();
      resolver.customTrackStreams['drive-file-2'] = () => delayedB.future;
      final int stopsBeforeB = player.stopCalls;
      final Future<void> loadB = handler.playTracks(<PlayableTrack>[
        songA,
        songB,
      ], startIndex: 1);
      await Future<void>.delayed(Duration.zero);
      expect(player.stopCalls, greaterThan(stopsBeforeB));
      expect(player.playing, isFalse);

      await handler.playTracks(<PlayableTrack>[
        songA,
        songB,
        songC,
      ], startIndex: 2);
      expect(player.playing, isTrue);
      expect(
        handler.currentSnapshot.currentTrack?.remoteFileId,
        'drive-file-3',
      );

      delayedB.complete(
        CloudStreamSource(streamUri: Uri.parse('https://example.test/song-b')),
      );
      await loadB;
      expect(
        player.loadCalls.map((call) => call.uri.toString()),
        isNot(contains('https://example.test/song-b')),
      );
      expect(player.playing, isTrue);
      expect(
        handler.currentSnapshot.currentTrack?.remoteFileId,
        'drive-file-3',
      );
    },
  );

  test(
    'pause invalidates an unresolved load and restores full volume',
    () async {
      final PlayableTrack song = _track(72);
      final Completer<CloudStreamSource> delayed =
          Completer<CloudStreamSource>();
      resolver.customTrackStreams[song.remoteFileId] = () => delayed.future;

      final Future<void> loading = handler.playTracks(<PlayableTrack>[song]);
      await Future<void>.delayed(Duration.zero);
      await handler.pause();
      delayed.complete(
        CloudStreamSource(streamUri: Uri.parse('https://example.test/late')),
      );
      await loading;

      expect(player.playing, isFalse);
      expect(player.loadCalls, isEmpty);
      expect(player.volume, 1.0);
      expect(player.volumeCalls, contains(1.0));
    },
  );

  test('task removal stops active playback and clears the player', () async {
    await handler.playTracks(<PlayableTrack>[_track(73)]);
    expect(player.playing, isTrue);

    await handler.onTaskRemoved();

    expect(player.playing, isFalse);
    expect(player.stopCalls, greaterThan(0));
    expect(player.volume, 1.0);
  });

  test('single-track playback appends related queue items once', () async {
    final _FakePlayerAdapter radioPlayer = _FakePlayerAdapter();
    final FluteAudioHandler radioHandler = FluteAudioHandler(
      streamResolver: _FakeStreamResolver(),
      playerAdapter: radioPlayer,
      queueManager: QueueManager(),
      onRelatedTracks: (List<PlayableTrack> seeds) async => <PlayableTrack>[
        _onlineTrack(75),
      ],
    );
    addTearDown(() async {
      await radioHandler.dispose();
      await radioPlayer.dispose();
    });

    await radioHandler.playTracks(<PlayableTrack>[_track(74)]);
    await Future<void>.delayed(Duration.zero);

    expect(
      radioHandler.currentSnapshot.currentTrack?.remoteFileId,
      'drive-file-74',
    );
    expect(radioHandler.currentSnapshot.queue, hasLength(2));
    expect(radioHandler.currentSnapshot.queue.last.remoteFileId, 'online-75');
  });

  test(
    'failed replacement stays stopped and exposes a retryable error',
    () async {
      final PlayableTrack songA = _track(1);
      final PlayableTrack songB = _track(2);
      await handler.playTracks(<PlayableTrack>[songA]);
      final Completer<CloudStreamSource> failingB =
          Completer<CloudStreamSource>();
      resolver.customTrackStreams['drive-file-2'] = () => failingB.future;
      final Future<void> loadB = handler.playTracks(<PlayableTrack>[
        songA,
        songB,
      ], startIndex: 1);
      await Future<void>.delayed(Duration.zero);
      expect(player.playing, isFalse);
      failingB.completeError(StateError('Song B resolution failed'));
      await loadB;
      expect(player.playing, isFalse);
      expect(
        handler.currentSnapshot.currentTrack?.remoteFileId,
        'drive-file-2',
      );
      expect(
        handler.currentSnapshot.errorMessage,
        contains('Song B resolution failed'),
      );
    },
  );

  test(
    'background source prewarming stays at two in-flight requests',
    () async {
      final List<Completer<CloudStreamSource>> gates =
          List<Completer<CloudStreamSource>>.generate(
            6,
            (_) => Completer<CloudStreamSource>(),
          );
      int active = 0;
      int maxActive = 0;
      final List<PlayableTrack> candidates = List<PlayableTrack>.generate(
        6,
        (int i) => _onlineTrack(i + 20),
      );
      for (int i = 0; i < candidates.length; i++) {
        resolver.customTrackStreams[candidates[i].remoteFileId] = () async {
          active += 1;
          if (active > maxActive) maxActive = active;
          try {
            return await gates[i].future;
          } finally {
            active -= 1;
          }
        };
      }

      handler.prewarmTracks(candidates, maxCount: candidates.length);
      await Future<void>.delayed(Duration.zero);
      expect(active, 2);
      expect(maxActive, 2);
      for (final Completer<CloudStreamSource> gate in gates) {
        if (!gate.isCompleted) {
          gate.complete(
            CloudStreamSource(
              streamUri: Uri.parse('https://test.invalid/audio'),
            ),
          );
        }
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(active, lessThanOrEqualTo(2));
      }
      expect(maxActive, 2);
    },
  );

  test(
    'pre-fetches upcoming track within 15s and reuses source on completion',
    () async {
      final PlayableTrack t1 = _track(1);
      final PlayableTrack t2 = _track(2);
      await handler.playTracks(<PlayableTrack>[t1, t2]);

      // Before 15s window (at 30s of 60s): no pre-fetch yet
      player.emitPosition(const Duration(seconds: 30));
      await Future<void>.delayed(Duration.zero);
      expect(resolver.resolvedFileIds, <String>['drive-file-1']);

      // Inside 15s window (at 46s of 60s): triggers pre-fetch once for track 2
      player.emitPosition(const Duration(seconds: 46));
      player.emitPosition(const Duration(seconds: 48));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(resolver.resolvedFileIds, <String>[
        'drive-file-1',
        'drive-file-2',
      ]);

      // Track 1 completes: auto-advance reuses pre-fetched source without another resolve
      player.emitCompleted();
      await Future<void>.delayed(Duration.zero);
      expect(resolver.resolvedFileIds, <String>[
        'drive-file-1',
        'drive-file-2',
      ]);
      expect(player.loadCalls.length, 2);
      expect(
        player.loadCalls.last.uri.toString(),
        'https://www.googleapis.com/drive/v3/files/drive-file-2?alt=media',
      );
      expect(handler.currentSnapshot.currentTrack, t2);
    },
  );

  test('recovers from mid-stream 401 by refreshing source at saved position (max 1 retry)', () async {
    final PlayableTrack t1 = _track(1);
    await handler.playTracks(<PlayableTrack>[t1]);

    player.emitPosition(const Duration(seconds: 42));
    await Future<void>.delayed(Duration.zero);

    // First 401 mid-stream refreshes token and resumes at 42s
    player.emitError(
      const AudioPlayerError(code: 401, message: 'HTTP 401 Unauthorized'),
    );
    await Future<void>.delayed(Duration.zero);

    expect(resolver.resolvedFileIds, <String>['drive-file-1', 'drive-file-1']);
    expect(player.loadCalls.length, 2);
    expect(player.loadCalls.last.headers['Authorization'], 'Bearer token-2');
    expect(player.loadCalls.last.initialPosition, const Duration(seconds: 42));
    expect(handler.currentSnapshot.errorMessage, isNull);
    expect(handler.currentSnapshot.isPlaying, isTrue);

    // Second 401 for the same track load stops retrying and surfaces error
    player.emitError(
      const AudioPlayerError(code: 401, message: 'HTTP 401 Unauthorized'),
    );
    await Future<void>.delayed(Duration.zero);

    expect(player.loadCalls.length, 2);
    expect(handler.currentSnapshot.processingState, FluteProcessingState.error);
    expect(handler.currentSnapshot.errorMessage, contains('expired'));
  });

  test('recovers when initial load throws 401 once', () async {
    player.errorToThrowOnNextLoad = const AudioPlayerError(
      code: 401,
      message: 'Response code: 401',
    );
    final PlayableTrack t1 = _track(1);
    await handler.playTracks(<PlayableTrack>[t1]);

    expect(player.loadCalls.length, 2);
    expect(player.loadCalls.last.headers['Authorization'], 'Bearer token-2');
    expect(handler.currentSnapshot.isPlaying, isTrue);
    expect(handler.currentSnapshot.errorMessage, isNull);
  });

  test('skipToPrevious restarts current track when position > 3s', () async {
    final PlayableTrack t1 = _track(1);
    final PlayableTrack t2 = _track(2);
    await handler.playTracks(<PlayableTrack>[t1, t2], startIndex: 1);

    player.emitPosition(const Duration(seconds: 10));
    await handler.skipToPrevious();
    expect(player.seekCalls.last, Duration.zero);
    expect(handler.currentSnapshot.currentTrack, t2);

    player.emitPosition(const Duration(seconds: 1));
    await handler.skipToPrevious();
    expect(handler.currentSnapshot.currentTrack, t1);
  });

  test(
    'PlaybackController Riverpod state stays synced with FluteAudioHandler',
    () async {
      final ProviderContainer container = ProviderContainer(
        overrides: [audioHandlerProvider.overrideWithValue(handler)],
      );
      addTearDown(container.dispose);

      final PlaybackController controller = container.read(
        playbackControllerProvider.notifier,
      );

      await controller.playTracks(<PlayableTrack>[_track(1), _track(2)]);
      await Future<void>.delayed(Duration.zero);

      FlutePlaybackSnapshot snap = container.read(playbackControllerProvider);
      expect(snap.isPlaying, isTrue);
      expect(snap.queue.length, 2);

      await controller.toggleShuffle();
      await controller.cycleRepeatMode();
      await Future<void>.delayed(Duration.zero);

      snap = container.read(playbackControllerProvider);
      expect(snap.shuffleEnabled, isTrue);
      expect(snap.repeatMode, FluteRepeatMode.all);
    },
  );

  test('404/trashed file auto-skips, prunes missing track, and emits noticeMessage', () async {
    final List<PlayableTrack> pruned = <PlayableTrack>[];
    final FluteAudioHandler pruningHandler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: player,
      queueManager: QueueManager(),
      onMissingTrack: (PlayableTrack track) async => pruned.add(track),
    );
    addTearDown(pruningHandler.dispose);

    final PlayableTrack t1 = _track(1);
    final PlayableTrack t2 = _track(2);
    resolver.missingFileIds.add(t1.remoteFileId);

    await pruningHandler.playTracks(<PlayableTrack>[t1, t2]);

    expect(pruned, <PlayableTrack>[t1]);
    expect(pruningHandler.currentSnapshot.currentTrack, t2);
    expect(pruningHandler.currentSnapshot.queue, <PlayableTrack>[t2]);
    expect(
      pruningHandler.currentSnapshot.noticeMessage,
      contains('removed from cloud storage and skipped'),
    );
    expect(pruningHandler.currentSnapshot.isPlaying, isTrue);
  });

  test(
    'infinite-loop guard stops cleanly when every track in queue is missing',
    () async {
      final List<PlayableTrack> pruned = <PlayableTrack>[];
      final FluteAudioHandler pruningHandler = FluteAudioHandler(
        streamResolver: resolver,
        playerAdapter: player,
        queueManager: QueueManager(),
        onMissingTrack: (PlayableTrack track) async => pruned.add(track),
      );
      addTearDown(pruningHandler.dispose);

      final PlayableTrack t1 = _track(1);
      final PlayableTrack t2 = _track(2);
      resolver.missingFileIds.addAll(<String>[
        t1.remoteFileId,
        t2.remoteFileId,
      ]);

      await pruningHandler.playTracks(<PlayableTrack>[t1, t2]);

      expect(pruned.length, 2);
      expect(pruningHandler.currentSnapshot.queue, isEmpty);
      expect(pruningHandler.currentSnapshot.isPlaying, isFalse);
      expect(
        pruningHandler.currentSnapshot.processingState,
        FluteProcessingState.error,
      );
      expect(
        pruningHandler.currentSnapshot.errorMessage,
        contains('No playable tracks remaining'),
      );
    },
  );

  test('mid-stream network error preserves position and retryPlayback resumes cleanly', () async {
    final PlayableTrack t1 = _track(1);
    await handler.playTracks(<PlayableTrack>[t1]);

    player.emitPosition(const Duration(seconds: 33));
    await Future<void>.delayed(Duration.zero);

    player.emitError(
      const AudioPlayerError(
        message: 'SocketException: Network is unreachable',
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(handler.currentSnapshot.canRetryNetwork, isTrue);
    expect(handler.currentSnapshot.position, const Duration(seconds: 33));
    expect(handler.currentSnapshot.isPlaying, isFalse);

    await handler.retryPlayback();

    expect(handler.currentSnapshot.canRetryNetwork, isFalse);
    expect(player.loadCalls.last.initialPosition, const Duration(seconds: 33));
    expect(handler.currentSnapshot.isPlaying, isTrue);
  });

  test('setPlaybackSpeed updates player speed and snapshot', () async {
    await handler.playTracks(<PlayableTrack>[_track(1)]);
    await handler.setPlaybackSpeed(1.5);

    expect(player.speedCalls, <double>[1.5]);
    expect(handler.currentSnapshot.playbackSpeed, 1.5);
  });

  test('sleep timer counts down and pauses playback on expiration', () async {
    final FluteAudioHandler timedHandler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: player,
      queueManager: QueueManager(),
      sleepTickDuration: const Duration(milliseconds: 20),
    );
    addTearDown(timedHandler.dispose);

    await timedHandler.playTracks(<PlayableTrack>[_track(1)]);
    expect(timedHandler.currentSnapshot.isPlaying, isTrue);

    timedHandler.setSleepTimer(
      SleepTimerOption.min15,
      customDuration: const Duration(milliseconds: 40),
    );
    expect(timedHandler.currentSnapshot.hasSleepTimer, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 90));

    expect(timedHandler.currentSnapshot.isPlaying, isFalse);
    expect(timedHandler.currentSnapshot.hasSleepTimer, isFalse);
  });

  test('sleep timer endOfTrack pauses cleanly at track completion', () async {
    await handler.playTracks(<PlayableTrack>[_track(1), _track(2)]);
    handler.setSleepTimer(SleepTimerOption.endOfTrack);
    expect(handler.currentSnapshot.sleepTimerEndOfTrack, isTrue);

    player.emitCompleted();
    await Future<void>.delayed(Duration.zero);

    expect(handler.currentSnapshot.isPlaying, isFalse);
    expect(handler.currentSnapshot.sleepTimerEndOfTrack, isFalse);
    expect(handler.currentSnapshot.currentTrack?.trackId, 1);
  });

  test(
    'updateTrackTitle and removeDeletedTracks keep active queue consistent',
    () async {
      final PlayableTrack t1 = _track(1);
      final PlayableTrack t2 = _track(2);
      await handler.playTracks(<PlayableTrack>[t1, t2]);

      handler.updateTrackTitle(1, 'Renamed Title');
      expect(handler.currentSnapshot.currentTrack?.title, 'Renamed Title');

      await handler.removeDeletedTracks(<String>{t1.remoteFileId});
      expect(handler.currentSnapshot.queue, <PlayableTrack>[t2]);
      expect(handler.currentSnapshot.currentTrack, t2);
    },
  );

  test(
    'streams YouTube link tracks on demand and skips unavailable links cleanly',
    () async {
      const PlayableTrack ytOk = PlayableTrack(
        trackId: 101,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'yt:dQw4w9WgXcQ',
        title: 'Synthwave Live Session',
        durationMs: 212000,
        sourceType: TrackSourceTypes.youtube,
        sourceUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      const PlayableTrack ytBad = PlayableTrack(
        trackId: 102,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'yt:bad12345678',
        title: 'Private Link Track',
        sourceType: TrackSourceTypes.youtube,
        sourceUrl: 'https://www.youtube.com/watch?v=bad12345678',
      );
      resolver.unavailableYouTubeUrls.add(ytBad.sourceUrl!);

      final List<PlayableTrack> pruned = <PlayableTrack>[];
      final FluteAudioHandler ytHandler = FluteAudioHandler(
        streamResolver: resolver,
        playerAdapter: player,
        queueManager: QueueManager(),
        onMissingTrack: (PlayableTrack track) async => pruned.add(track),
      );
      addTearDown(ytHandler.dispose);

      await ytHandler.playTracks(<PlayableTrack>[ytBad, ytOk]);

      expect(pruned, <PlayableTrack>[ytBad]);
      expect(ytHandler.currentSnapshot.currentTrack, ytOk);
      expect(ytHandler.currentSnapshot.noticeMessage, contains('unavailable'));
      expect(resolver.resolvedYouTubeUrls, <String>[ytOk.sourceUrl!]);
      expect(
        player.loadCalls.last.uri.toString(),
        contains('googlevideo.com/videoplayback'),
      );
      // Cold streams start natively; a warmed stream may use the RAM proxy.
      expect(player.loadCalls.last.byteStreamFactory, isNull);
      expect(player.loadCalls.last.contentLength, 4096);
      expect(player.loadCalls.last.contentType, 'audio/mp4');
    },
  );

  test('keeps YouTube track in library on transient Source error / 403 and surfaces errorMessage', () async {
    const PlayableTrack ytTrack = PlayableTrack(
      trackId: 201,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'yt:sourceErr01',
      title: 'Night Drive Mix',
      durationMs: 200000,
      sourceType: TrackSourceTypes.youtube,
      sourceUrl: 'https://www.youtube.com/watch?v=sourceErr01',
    );
    player.persistentLoadError = const AudioPlayerError(
      message: 'Source error',
    );

    final List<PlayableTrack> pruned = <PlayableTrack>[];
    final FluteAudioHandler ytHandler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: player,
      queueManager: QueueManager(),
      onMissingTrack: (PlayableTrack track) async => pruned.add(track),
    );
    addTearDown(ytHandler.dispose);

    await ytHandler.playTracks(<PlayableTrack>[ytTrack]);

    // Retried once cleanly, did NOT prune the YouTube track, and surfaced UI error.
    expect(resolver.resolvedYouTubeUrls.length, 2);
    expect(pruned, isEmpty);
    expect(ytHandler.currentSnapshot.currentTrack, ytTrack);
    expect(
      ytHandler.currentSnapshot.processingState,
      FluteProcessingState.error,
    );
    expect(
      ytHandler.currentSnapshot.errorMessage,
      'The stream could not be read. Tap Retry.',
    );
    expect(
      ytHandler.currentSnapshot.errorMessage,
      isNot(contains('No lower bitrate fallbacks')),
    );
  });

  test('online track self-heals via bitrate step-down retry and pre-resolves next queued online track', () async {
    const PlayableTrack online1 = PlayableTrack(
      trackId: 301,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'online:jiosaavn:s-1',
      title: 'Step Down Hit',
      durationMs: 200000,
      sourceType: TrackSourceTypes.online,
      sourceUrl: 'enc-s1',
    );
    const PlayableTrack online2 = PlayableTrack(
      trackId: 302,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'online:jiosaavn:s-2',
      title: 'Next Instant Hit',
      durationMs: 210000,
      sourceType: TrackSourceTypes.online,
      sourceUrl: 'enc-s2',
    );

    // First attempt (_320.mp4) hits Source error -> auto steps down to _160.mp4
    player.errorToThrowOnNextLoad = const AudioPlayerError(
      message: 'Source error (HTTP 404 on 320)',
    );

    await handler.playTracks(<PlayableTrack>[online1, online2]);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(
      player.loadCalls.last.uri.toString(),
      'https://aac.saavncdn.com/online:jiosaavn:s-1_160.mp4',
    );
    expect(handler.currentSnapshot.isPlaying, isTrue);
    expect(handler.currentSnapshot.errorMessage, isNull);
    // Immediate background pre-resolution warmed next online track!
    expect(resolver.resolvedFileIds, contains('online:jiosaavn:s-2:step0'));
  });

  test('online queue gracefully skips unplayable track with notice and prevents infinite loop when offline, plus silent backoff reconnects', () async {
    const PlayableTrack onlineBad = PlayableTrack(
      trackId: 401,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'online:jiosaavn:bad',
      title: 'Broken CDN Track',
      sourceType: TrackSourceTypes.online,
      sourceUrl: 'enc-bad',
    );
    const PlayableTrack driveGood = PlayableTrack(
      trackId: 402,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'drive-good',
      title: 'Healthy Drive Song',
      sourceType: TrackSourceTypes.cloud,
    );

    final List<PlayableTrack> pruned = <PlayableTrack>[];
    final _StubStepFailPlayer selectivePlayer = _StubStepFailPlayer(
      failHostsContaining: 'bad',
    );
    addTearDown(selectivePlayer.dispose);

    final FluteAudioHandler selfHealHandler = FluteAudioHandler(
      streamResolver: resolver,
      playerAdapter: selectivePlayer,
      queueManager: QueueManager(),
      reconnectBackoffDelays: const <Duration>[
        Duration(milliseconds: 15),
        Duration(milliseconds: 25),
      ],
      onMissingTrack: (PlayableTrack t) async => pruned.add(t),
    );
    addTearDown(selfHealHandler.dispose);

    await selfHealHandler.playTracks(<PlayableTrack>[onlineBad, driveGood]);
    await Future<void>.delayed(Duration.zero);

    // Skipped broken online track cleanly WITHOUT pruning it from library
    expect(pruned, isEmpty);
    expect(selfHealHandler.currentSnapshot.currentTrack, driveGood);
    expect(selfHealHandler.currentSnapshot.isPlaying, isTrue);
    expect(
      selfHealHandler.currentSnapshot.noticeMessage,
      'Skipped unavailable song',
    );

    // Offline backoff reconnect test: drops mid-stream at 25s, fails 1st retry, succeeds 2nd retry
    await selfHealHandler.playTracks(<PlayableTrack>[driveGood]);
    selectivePlayer.emitPosition(const Duration(seconds: 25));
    await Future<void>.delayed(Duration.zero);

    selectivePlayer.remainingNetworkDrops = 1;
    selectivePlayer.emitError(
      const AudioPlayerError(message: 'SocketException: Connection reset'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      selfHealHandler.currentSnapshot.noticeMessage,
      contains('reconnecting'),
    );

    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(selfHealHandler.currentSnapshot.isPlaying, isTrue);
    expect(selectivePlayer.lastInitialPosition, const Duration(seconds: 25));

    // Infinite loop guard when ALL tracks fail cleanly stops without endless recursion
    selectivePlayer.failAll = true;
    await selfHealHandler.playTracks(<PlayableTrack>[
      onlineBad,
      const PlayableTrack(
        trackId: 403,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:jiosaavn:bad2',
        title: 'Also Broken',
        sourceType: TrackSourceTypes.online,
        sourceUrl: 'enc-bad2',
      ),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(selfHealHandler.currentSnapshot.isPlaying, isFalse);
    expect(
      selfHealHandler.currentSnapshot.errorMessage,
      contains('No playable tracks remaining'),
    );
  });

  test(
    'unconfirmed alternate is not played and sleep timer fades playback',
    () async {
      final _StubStepFailPlayer fadePlayer = _StubStepFailPlayer(
        failHostsContaining: 'dead-youtube-stream',
      );
      addTearDown(fadePlayer.dispose);

      final _FakeStreamResolver fallbackResolver = _FakeStreamResolver();
      const PlayableTrack primaryBroken = PlayableTrack(
        trackId: 501,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:youtube:dead-youtube-stream',
        title: 'Aurora Nights',
        artist: 'Synth Duo',
        durationMs: 180000,
        sourceType: TrackSourceTypes.online,
        sourceProvider: 'youtube',
        sourceUrl: 'https://www.youtube.com/watch?v=dead-youtube-stream',
      );
      const PlayableTrack healthyAlternate = PlayableTrack(
        trackId: 501,
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'online:jiosaavn:healthy-alt',
        title: 'Aurora Nights',
        artist: 'Synth Duo',
        durationMs: 180000,
        sourceType: TrackSourceTypes.online,
        sourceProvider: 'jiosaavn',
        sourceUrl: 'enc-healthy-alt',
      );
      fallbackResolver
              .crossProviderFallbacks['online:youtube:dead-youtube-stream'] =
          healthyAlternate;

      final FluteAudioHandler customHandler = FluteAudioHandler(
        streamResolver: fallbackResolver,
        playerAdapter: fadePlayer,
        queueManager: QueueManager(),
        sleepTickDuration: const Duration(milliseconds: 12),
        sleepFadeDuration: const Duration(milliseconds: 36),
      );
      addTearDown(customHandler.dispose);

      await customHandler.playTracks(<PlayableTrack>[primaryBroken]);
      await Future<void>.delayed(Duration.zero);

      expect(customHandler.currentSnapshot.isPlaying, isFalse);
      expect(customHandler.currentSnapshot.errorMessage, isNotNull);
      expect(
        fallbackResolver.resolvedFileIds.any(
          (id) => id.contains('healthy-alt'),
        ),
        isFalse,
      );

      await customHandler.playTracks(<PlayableTrack>[healthyAlternate]);
      expect(customHandler.currentSnapshot.isPlaying, isTrue);

      // Sleep timer fades volume smoothly over final window, pauses, and resets to 1.0
      fadePlayer.volumeCalls.clear();
      customHandler.setSleepTimer(
        SleepTimerOption.min15,
        customDuration: const Duration(milliseconds: 48),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(customHandler.currentSnapshot.isPlaying, isFalse);
      expect(
        fadePlayer.volumeCalls.any((double v) => v > 0.0 && v < 1.0),
        isTrue,
      );
      expect(fadePlayer.volumeCalls, contains(0.0));
      expect(fadePlayer.volumeCalls.last, 1.0);
    },
  );

  test('rejects a stale index instead of playing another queue item', () async {
    await handler.playTracks(
      <PlayableTrack>[_track(1), _track(2)],
      startIndex: 0,
      expectedTrackId: 2,
      seedRelatedRadio: false,
    );
    expect(player.loadCalls, isEmpty);
    expect(handler.currentSnapshot.errorMessage, contains('selected track'));
  });

  test('late resolution cannot bind to a newer selection', () async {
    final PlayableTrack first = _track(81);
    final PlayableTrack second = _track(82);
    final Completer<CloudStreamSource> delayed = Completer<CloudStreamSource>();
    resolver.customTrackStreams[first.remoteFileId] = () => delayed.future;
    final Future<void> pending = handler.playTracks(
      <PlayableTrack>[first],
      expectedTrackId: first.trackId,
      seedRelatedRadio: false,
    );
    await Future<void>.delayed(Duration.zero);
    await handler.playTracks(
      <PlayableTrack>[second],
      expectedTrackId: second.trackId,
      seedRelatedRadio: false,
    );
    delayed.complete(
      CloudStreamSource(streamUri: Uri.parse('https://example.test/first')),
    );
    await pending;
    expect(player.loadCalls, hasLength(1));
    expect((player.loadCalls.single.tag as MediaItem).id, second.mediaId);
    expect(
      player.loadCalls.single.uri.toString(),
      contains(second.remoteFileId),
    );
    expect(handler.currentSnapshot.currentTrack?.trackId, second.trackId);
  });

  test('cached load failure refreshes the same track once', () async {
    final PlayableTrack track = _onlineTrack(93);
    int calls = 0;
    resolver.customTrackStreams[track.remoteFileId] = () async {
      calls++;
      return CloudStreamSource(
        streamUri: Uri.parse('https://example.test/stream$calls'),
      );
    };
    await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
    player.errorToThrowOnNextLoad = const AudioPlayerError(
      code: 403,
      message: 'HTTP 403',
    );
    await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);

    expect(resolver.resolutionCalls.map((call) => call.forceRefresh), <bool>[
      false,
      true,
    ]);
    expect(
      resolver.resolutionCalls.every((call) => call.trackId == track.trackId),
      isTrue,
    );
    expect(player.loadCalls.last.uri.path, '/stream2');
    expect((player.loadCalls.last.tag as MediaItem).id, track.mediaId);
    expect(handler.currentSnapshot.isPlaying, isTrue);
  });

  test('failed refresh evicts the stream and reports expiry', () async {
    final PlayableTrack track = _onlineTrack(94);
    int calls = 0;
    resolver.customTrackStreams[track.remoteFileId] = () async {
      calls++;
      return CloudStreamSource(
        streamUri: Uri.parse('https://example.test/stream$calls'),
      );
    };
    await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
    player.persistentLoadError = const AudioPlayerError(
      code: 403,
      message: 'HTTP 403',
    );
    await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
    expect(calls, 2);
    expect(handler.currentSnapshot.errorMessage, contains('expired'));
    expect(handler.currentSnapshot.isPlaying, isFalse);

    player.persistentLoadError = null;
    await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
    expect(calls, 3);
    expect(resolver.resolutionCalls.last.forceRefresh, isTrue);
    expect(player.loadCalls.last.uri.path, '/stream3');
  });

  test(
    'runtime failure evicts cached URL and reports unavailable uploads',
    () async {
      final PlayableTrack track = _onlineTrack(95);
      int calls = 0;
      resolver.customTrackStreams[track.remoteFileId] = () async {
        calls++;
        return CloudStreamSource(
          streamUri: Uri.parse('https://example.test/stream$calls'),
        );
      };
      await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
      await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);
      player.persistentLoadError = const AudioPlayerError(
        code: 404,
        message: 'HTTP 404',
      );
      player.emitError(const AudioPlayerError(code: 404, message: 'HTTP 404'));
      await Future<void>.delayed(Duration.zero);
      expect(resolver.resolutionCalls.map((call) => call.forceRefresh), <bool>[
        false,
        true,
      ]);
      expect(handler.currentSnapshot.errorMessage, contains('unavailable'));
      expect(handler.currentSnapshot.currentTrack?.trackId, track.trackId);
    },
  );

  test('stream cache distinguishes rows sharing a remote source ID', () async {
    final PlayableTrack first = _onlineTrack(91);
    final PlayableTrack second = PlayableTrack(
      trackId: 92,
      cloudType: first.cloudType,
      remoteFileId: first.remoteFileId,
      title: first.title,
      sourceType: first.sourceType,
      sourceProvider: first.sourceProvider,
      sourceUrl: first.sourceUrl,
    );
    int calls = 0;
    resolver.customTrackStreams[first.remoteFileId] = () async {
      calls++;
      return CloudStreamSource(
        streamUri: Uri.parse('https://example.test/stream$calls'),
      );
    };
    await handler.playTracks(<PlayableTrack>[first], seedRelatedRadio: false);
    await handler.playTracks(<PlayableTrack>[second], seedRelatedRadio: false);
    await handler.playTracks(<PlayableTrack>[first], seedRelatedRadio: false);
    expect(calls, 2);
    expect(player.loadCalls.last.uri.path, '/stream1');
    expect((player.loadCalls.last.tag as MediaItem).id, first.mediaId);
  });

  test(
    'verified failover plays a matching source under the original queue item',
    () async {
      final PlayableTrack primary = _matchTrack(
        source: 'primary',
        provider: 'jiosaavn',
      );
      final PlayableTrack alternate = _matchTrack(
        source: 'alternate',
        provider: 'youtube',
      );
      player._duration = const Duration(seconds: 180);
      player.loadErrorsByPath['/primary'] = const AudioPlayerError(
        code: 403,
        message: 'HTTP 403',
      );
      resolver.verifiedFallbacks = <PlayableTrack>[alternate];
      for (final PlayableTrack track in <PlayableTrack>[primary, alternate]) {
        final String path = track == primary ? '/primary' : '/alternate';
        resolver.customTrackStreams[track.remoteFileId] = () async =>
            CloudStreamSource(streamUri: Uri.https('example.test', path));
      }

      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);
      expect(player.loadCalls.map((call) => call.uri.path), <String>[
        '/primary',
        '/primary',
        '/alternate',
      ]);
      expect(resolver.resolutionCalls.map((call) => call.forceRefresh), <bool>[
        false,
        true,
        true,
      ]);
      expect(resolver.fallbackSearches, <String>[primary.playbackKey]);
      final MediaItem tag = player.loadCalls.last.tag! as MediaItem;
      expect(tag.id, primary.mediaId);
      expect(tag.title, primary.title);
      expect(tag.artist, primary.artist);
      expect(tag.artUri.toString(), primary.artworkUrl);
      expect(handler.currentSnapshot.currentTrack, primary);
      expect(handler.currentSnapshot.isPlaying, isTrue);

      final int resolutions = resolver.resolutionCalls.length;
      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);
      expect(resolver.resolutionCalls, hasLength(resolutions));
      expect(player.loadCalls.last.uri.path, '/alternate');
    },
  );

  test(
    'rejects wrong artists, variants, unrelated songs and distant durations',
    () async {
      final PlayableTrack primary = _matchTrack(
        source: 'primary',
        provider: 'jiosaavn',
      );
      player.loadErrorsByPath['/primary'] = const AudioPlayerError(
        code: 403,
        message: 'HTTP 403',
      );
      resolver.customTrackStreams[primary.remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri.https('example.test', '/primary'));
      resolver.verifiedFallbacks = <PlayableTrack>[
        _matchTrack(
          source: 'artist',
          provider: 'youtube',
          artist: 'Other Artist',
        ),
        for (final String version in <String>[
          'cover',
          'remix',
          'slowed',
          'live',
          'instrumental',
          '8d',
          'lofi',
          'reverb',
          'karaoke',
          'ringtone',
          'status',
          'shorts',
          'mashup',
        ])
          _matchTrack(
            source: version,
            provider: 'newpipe',
            title: 'Aurora Nights ($version)',
          ),
        _matchTrack(
          source: 'unrelated',
          provider: 'youtube',
          title: 'Aurora Nights In Another World Forever',
        ),
        _matchTrack(source: 'long', provider: 'audius', durationMs: 240000),
        _matchTrack(source: 'noartist', provider: 'youtube', artist: null),
      ];

      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);
      expect(resolver.fallbackSearches, hasLength(1));
      expect(resolver.resolvedTrackSources, everyElement(primary.remoteFileId));
      expect(player.loadCalls, hasLength(2));
      expect(handler.currentSnapshot.isPlaying, isFalse);
      expect(handler.currentSnapshot.errorMessage, isNotNull);
    },
  );

  test('tries up to three verified sources in duration order', () async {
    final PlayableTrack primary = _matchTrack(
      source: 'primary',
      provider: 'jiosaavn',
    );
    final List<PlayableTrack> alternatives = <PlayableTrack>[
      _matchTrack(source: 'alt1', provider: 'youtube', durationMs: 180000),
      _matchTrack(source: 'alt2', provider: 'newpipe', durationMs: 181000),
      _matchTrack(source: 'alt3', provider: 'audius', durationMs: 182000),
      _matchTrack(source: 'alt4', provider: 'youtube', durationMs: 183000),
    ];
    player._duration = const Duration(seconds: 180);
    for (final PlayableTrack track in <PlayableTrack>[
      primary,
      ...alternatives,
    ]) {
      final String source = track.remoteFileId.split(':').last;
      resolver.customTrackStreams[track.remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri.https('example.test', '/$source'));
      if (source != 'alt3' && source != 'alt4') {
        player.loadErrorsByPath['/$source'] = const AudioPlayerError(
          code: 403,
          message: 'HTTP 403',
        );
      }
    }
    resolver.verifiedFallbacks = alternatives.reversed.toList();
    await handler.playTracks(<PlayableTrack>[primary], seedRelatedRadio: false);
    expect(player.loadCalls.map((call) => call.uri.path), <String>[
      '/primary',
      '/primary',
      '/alt1',
      '/alt2',
      '/alt3',
    ]);
    expect(handler.currentSnapshot.isPlaying, isTrue);
    expect((player.loadCalls.last.tag as MediaItem).id, primary.mediaId);
    expect(
      resolver.resolvedTrackSources,
      isNot(contains(alternatives.last.remoteFileId)),
    );
  });

  test(
    'a failed alternate advances to the next verified source during playback',
    () async {
      final PlayableTrack primary = _matchTrack(
        source: 'primary',
        provider: 'jiosaavn',
      );
      final PlayableTrack first = _matchTrack(
        source: 'first',
        provider: 'youtube',
      );
      final PlayableTrack second = _matchTrack(
        source: 'second',
        provider: 'newpipe',
        durationMs: 181000,
      );
      player._duration = const Duration(seconds: 180);
      player.loadErrorsByPath['/primary'] = const AudioPlayerError(
        code: 403,
        message: 'HTTP 403',
      );
      for (final PlayableTrack track in <PlayableTrack>[
        primary,
        first,
        second,
      ]) {
        final String source = track.remoteFileId.split(':').last;
        resolver.customTrackStreams[track.remoteFileId] = () async =>
            CloudStreamSource(streamUri: Uri.https('example.test', '/$source'));
      }
      resolver.verifiedFallbacks = <PlayableTrack>[first, second];
      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);
      player.emitError(const AudioPlayerError(code: 404, message: 'HTTP 404'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(player.loadCalls.last.uri.path, '/second');
      expect(handler.currentSnapshot.isPlaying, isTrue);
      expect(resolver.fallbackSearches, hasLength(1));
    },
  );
  test(
    'resolution failures retry once and reject invalid alternate streams',
    () async {
      final PlayableTrack primary = _matchTrack(
        source: 'primary',
        provider: 'jiosaavn',
      );
      final PlayableTrack invalid = _matchTrack(
        source: 'invalid',
        provider: 'youtube',
      );
      final PlayableTrack mismatch = _matchTrack(
        source: 'mismatch',
        provider: 'newpipe',
        durationMs: 181000,
      );
      final PlayableTrack good = _matchTrack(
        source: 'good',
        provider: 'audius',
        durationMs: 182000,
      );
      player._duration = const Duration(seconds: 180);
      player.durationsByPath['/mismatch'] = const Duration(seconds: 240);
      resolver.customTrackStreams[primary.remoteFileId] = () async =>
          throw const OnlineMusicException(
            'Source unavailable',
            code: 'no_audio_stream',
          );
      resolver.customTrackStreams[invalid.remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri());
      for (final PlayableTrack track in <PlayableTrack>[mismatch, good]) {
        final String source = track.remoteFileId.split(':').last;
        resolver.customTrackStreams[track.remoteFileId] = () async =>
            CloudStreamSource(streamUri: Uri.https('example.test', '/$source'));
      }
      resolver.verifiedFallbacks = <PlayableTrack>[good, mismatch, invalid];
      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);
      expect(
        resolver.resolutionCalls.take(2).map((call) => call.forceRefresh),
        <bool>[false, true],
      );
      expect(resolver.resolvedTrackSources, <String>[
        primary.remoteFileId,
        primary.remoteFileId,
        invalid.remoteFileId,
        mismatch.remoteFileId,
        good.remoteFileId,
      ]);
      expect(player.loadCalls.map((call) => call.uri.path), <String>[
        '/mismatch',
        '/good',
      ]);
      expect(player.playCalls, 1);
      expect(handler.currentSnapshot.isPlaying, isTrue);
    },
  );

  test(
    'label-channel uploads with artist in title pass Tier 1 failover',
    () async {
      final PlayableTrack primary = _matchTrack(
        source: 'primary',
        provider: 'jiosaavn',
        title: 'Arabic Kuthu',
        artist: 'Anirudh Ravichander',
        durationMs: 240000,
      );
      final PlayableTrack labelUpload = _matchTrack(
        source: 'sony-south',
        provider: 'newpipe',
        title:
            'Arabic Kuthu (Official Video) [4K] | Beast | Anirudh Ravichander',
        artist: 'Sony Music South',
        durationMs: 245000,
      );
      player._duration = const Duration(seconds: 245);
      player.loadErrorsByPath['/primary'] = const AudioPlayerError(
        code: 403,
        message: 'HTTP 403',
      );
      resolver.customTrackStreams[primary.remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri.https('example.test', '/primary'));
      resolver.customTrackStreams[labelUpload.remoteFileId] = () async =>
          CloudStreamSource(
            streamUri: Uri.https('example.test', '/sony-south'),
          );
      resolver.verifiedFallbacks = <PlayableTrack>[labelUpload];

      await handler.playTracks(<PlayableTrack>[
        primary,
      ], seedRelatedRadio: false);

      expect(player.loadCalls.last.uri.path, '/sony-south');
      expect(handler.currentSnapshot.isPlaying, isTrue);
      expect(handler.currentSnapshot.currentTrack, primary);
    },
  );

  test('video/lyrical uploads with 15-25s intro/outro pass Tier 2 failover when Tier 1 has no stream', () async {
    final PlayableTrack primary = _matchTrack(
      source: 'primary',
      provider: 'jiosaavn',
      title: 'Aurora Nights',
      artist: 'Synth Duo',
      durationMs: 180000,
    );
    final PlayableTrack tier1Dead = _matchTrack(
      source: 'tier1-dead',
      provider: 'youtube',
      title: 'Aurora Nights (Audio)',
      artist: 'Synth Duo - Topic',
      durationMs: 181000,
    );
    final PlayableTrack tier2Lyrical = _matchTrack(
      source: 'tier2-lyrical',
      provider: 'newpipe',
      title: 'Aurora Nights (Lyrical) [HD] | Synth Duo',
      artist: 'T-Series',
      durationMs: 202000, // +22s intro/outro
    );
    player.loadErrorsByPath['/primary'] = const AudioPlayerError(
      code: 404,
      message: 'HTTP 404',
    );
    player.loadErrorsByPath['/tier1-dead'] = const AudioPlayerError(
      code: 403,
      message: 'HTTP 403',
    );
    player.durationsByPath['/tier2-lyrical'] = const Duration(seconds: 202);
    for (final PlayableTrack track in <PlayableTrack>[
      primary,
      tier1Dead,
      tier2Lyrical,
    ]) {
      final String source = track.remoteFileId.split(':').last;
      resolver.customTrackStreams[track.remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri.https('example.test', '/$source'));
    }
    resolver.verifiedFallbacks = <PlayableTrack>[tier2Lyrical, tier1Dead];

    await handler.playTracks(<PlayableTrack>[primary], seedRelatedRadio: false);

    expect(player.loadCalls.map((call) => call.uri.path), <String>[
      '/primary',
      '/primary',
      '/tier1-dead',
      '/tier2-lyrical',
    ]);
    expect(handler.currentSnapshot.isPlaying, isTrue);
    expect(handler.currentSnapshot.currentTrack, primary);
  });

  test('multi-candidate failover tries up to 6 candidates past 403 and preview URLs until one plays', () async {
    final PlayableTrack primary = _matchTrack(
      source: 'primary',
      provider: 'jiosaavn',
    );
    final List<PlayableTrack> candidates = <PlayableTrack>[
      _matchTrack(source: 'alt1', provider: 'youtube', durationMs: 180000),
      _matchTrack(source: 'alt2', provider: 'newpipe', durationMs: 181000),
      _matchTrack(source: 'alt3', provider: 'audius', durationMs: 182000),
      _matchTrack(source: 'alt4', provider: 'ytmusic', durationMs: 183000),
      _matchTrack(source: 'alt5', provider: 'youtube', durationMs: 184000),
      _matchTrack(source: 'alt6', provider: 'newpipe', durationMs: 185000),
    ];
    player._duration = const Duration(seconds: 185);
    player.loadErrorsByPath['/primary'] = const AudioPlayerError(
      code: 403,
      message: 'HTTP 403',
    );
    resolver.customTrackStreams[primary.remoteFileId] = () async =>
        CloudStreamSource(streamUri: Uri.https('example.test', '/primary'));
    // alt1..alt4 fail with 403/Source error, alt5 returns a 30s preview URL, alt6 works.
    for (int i = 0; i < 4; i++) {
      final String src = 'alt${i + 1}';
      resolver.customTrackStreams[candidates[i].remoteFileId] = () async =>
          CloudStreamSource(streamUri: Uri.https('example.test', '/$src'));
      player.loadErrorsByPath['/$src'] = const AudioPlayerError(
        code: 403,
        message: 'HTTP 403',
      );
    }
    resolver.customTrackStreams[candidates[4].remoteFileId] = () async =>
        CloudStreamSource(
          streamUri: Uri.parse('https://preview.saavncdn.com/clip_preview.mp4'),
        );
    resolver.customTrackStreams[candidates[5].remoteFileId] = () async =>
        CloudStreamSource(streamUri: Uri.https('example.test', '/alt6'));
    resolver.verifiedFallbacks = candidates.reversed.toList();

    await handler.playTracks(<PlayableTrack>[primary], seedRelatedRadio: false);

    expect(player.loadCalls.last.uri.path, '/alt6');
    expect(
      player.loadCalls.any(
        (call) => call.uri.host.contains('preview.saavncdn.com'),
      ),
      isFalse,
    );
    expect(handler.currentSnapshot.isPlaying, isTrue);
    final MediaItem tag = player.loadCalls.last.tag! as MediaItem;
    expect(tag.title, primary.title);
    expect(tag.artist, primary.artist);
  });

  test(
    'stall timeout steps down bitrate (retryStep 1 & 2) before failover',
    () async {
      final PlayableTrack track = _matchTrack(
        source: 'stall-jio',
        provider: 'jiosaavn',
      );
      final List<int> seenSteps = <int>[];
      resolver.customTrackStreamsWithStep[track.remoteFileId] =
          (int step) async {
            seenSteps.add(step);
            return CloudStreamSource(
              streamUri: Uri.https('example.test', '/step-$step'),
            );
          };
      player.loadErrorsByPath['/step-0'] = const AudioPlayerError(
        message: 'Audio buffering timed out',
      );
      player.loadErrorsByPath['/step-1'] = const AudioPlayerError(
        message: 'Audio buffering timed out',
      );

      await handler.playTracks(<PlayableTrack>[track], seedRelatedRadio: false);

      expect(seenSteps, <int>[0, 1, 2]);
      expect(player.loadCalls.last.uri.path, '/step-2');
      expect(handler.currentSnapshot.isPlaying, isTrue);
    },
  );

  test('same-URL newpipe candidate rescues failing ytmusic track in verified failover', () async {
    const String sharedWatchUrl = 'https://www.youtube.com/watch?v=jhol1234567';
    const PlayableTrack ytMusicSeed = PlayableTrack(
      trackId: 777,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'online:ytmusic:jhol1234567',
      title: 'Jhol',
      artist: 'Maanu, Annural Khalid',
      durationMs: 265000,
      sourceType: TrackSourceTypes.online,
      sourceProvider: 'ytmusic',
      sourceUrl: sharedWatchUrl,
    );
    const PlayableTrack newPipeRescue = PlayableTrack(
      trackId: 777,
      cloudType: CloudProviderType.googleDrive,
      remoteFileId: 'online:newpipe:jhol_np',
      title: 'Jhol',
      artist: 'Maanu, Annural Khalid',
      durationMs: 265000,
      sourceType: TrackSourceTypes.online,
      sourceProvider: 'newpipe',
      sourceUrl: sharedWatchUrl,
    );

    resolver.customTrackStreams[ytMusicSeed.remoteFileId] = () async =>
        throw const OnlineMusicException(
          'Explode failed',
          code: 'youtube_stream_error',
        );
    resolver.customTrackStreams[newPipeRescue.remoteFileId] = () async =>
        CloudStreamSource(
          streamUri: Uri.https('example.test', '/newpipe-jhol'),
        );
    player.durationsByPath['/newpipe-jhol'] = const Duration(seconds: 265);
    resolver.verifiedFallbacks = <PlayableTrack>[newPipeRescue];

    await handler.playTracks(<PlayableTrack>[
      ytMusicSeed,
    ], seedRelatedRadio: false);

    expect(player.loadCalls.last.uri.path, '/newpipe-jhol');
    expect(handler.currentSnapshot.isPlaying, isTrue);
  });

  test('optimistic togglePlayPause flips immediately, guards stale stream echoes, rolls back on error, and resolves rapid taps to latest intent', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final _DelayedPlayPausePlayer delayedPlayer = _DelayedPlayPausePlayer();
    final _FakeStreamResolver delayedResolver = _FakeStreamResolver();
    final FluteAudioHandler delayedHandler = FluteAudioHandler(
      streamResolver: delayedResolver,
      playerAdapter: delayedPlayer,
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        audioHandlerProvider.overrideWith((Ref ref) {
          ref.onDispose(delayedHandler.dispose);
          return delayedHandler;
        }),
      ],
    );
    addTearDown(container.dispose);

    await delayedHandler.playTracks(<PlayableTrack>[_track(801)]);
    expect(container.read(playbackControllerProvider).isPlaying, isTrue);

    // 1. Pause flips synchronously on Frame 0 before delayed adapter finishes
    delayedPlayer.pauseCompleter = Completer<void>();
    final Future<void> pauseFuture = container
        .read(playbackControllerProvider.notifier)
        .togglePlayPause();
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);

    // Stale `playingStream(true)` echo mid-transition must NOT flip UI back
    delayedPlayer.emitPlayingEcho(true);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);

    delayedPlayer.pauseCompleter!.complete();
    await pauseFuture;
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);

    // 2. Adapter error on play() rolls back optimistic UI state cleanly
    delayedPlayer.playCompleter = Completer<void>();
    final Future<void> failedPlay = container
        .read(playbackControllerProvider.notifier)
        .togglePlayPause();
    expect(container.read(playbackControllerProvider).isPlaying, isTrue);
    delayedPlayer.playCompleter!.completeError(StateError('audio focus lost'));
    await expectLater(failedPlay, throwsStateError);
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);

    // 3. Rapid consecutive Play -> Pause leaves latest intent (false) active
    final List<bool> statesSeen = <bool>[];
    final ProviderSubscription<bool> sub = container.listen<bool>(
      playbackControllerProvider.select(
        (FlutePlaybackSnapshot s) => s.isPlaying,
      ),
      (_, bool next) => statesSeen.add(next),
      fireImmediately: true,
    );
    addTearDown(sub.close);

    final Completer<void> firstPlay = Completer<void>();
    final Completer<void> secondPause = Completer<void>();
    delayedPlayer.playCompleter = firstPlay;
    final Future<void> rapidPlay = container
        .read(playbackControllerProvider.notifier)
        .play();
    expect(container.read(playbackControllerProvider).isPlaying, isTrue);

    delayedPlayer.pauseCompleter = secondPause;
    final Future<void> rapidPause = container
        .read(playbackControllerProvider.notifier)
        .pause();
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);

    firstPlay.complete();
    secondPause.complete();
    await Future.wait(<Future<void>>[rapidPlay, rapidPause]);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(playbackControllerProvider).isPlaying, isFalse);
    expect(statesSeen, <bool>[false, true, false]);
  });

  test(
    '5-second active listen threshold blocks quick skips & scrubs from incrementing playCount, supports pause/resume accumulation, and resets on repeat-one loop',
    () async {
      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final _FakeStreamResolver resolver = _FakeStreamResolver();
      final List<int> countedTrackIds = <int>[];
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: resolver,
        playerAdapter: player,
        onTrackStarted: (PlayableTrack track) async {
          countedTrackIds.add(track.trackId);
        },
      );
      addTearDown(handler.dispose);

      const PlayableTrack t1 = PlayableTrack(
        trackId: 101,
        title: 'First Song',
        artist: 'Artist A',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-101',
        durationMs: 180000,
      );
      const PlayableTrack t2 = PlayableTrack(
        trackId: 102,
        title: 'Second Song',
        artist: 'Artist B',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-102',
        durationMs: 180000,
      );

      // 1. Start track 1 and listen for only 3s before skipping -> MUST NOT count.
      await handler.playTracks(<PlayableTrack>[t1, t2]);
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, isEmpty);
      for (int sec = 1; sec <= 3; sec++) {
        player.emitPosition(Duration(seconds: sec));
        await Future<void>.delayed(Duration.zero);
      }
      expect(countedTrackIds, isEmpty);

      // Skip to track 2 before reaching 5s -> track 1 still uncounted.
      await handler.skipToNext();
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, isEmpty);

      // 2. Scrubbing/seeking forward 0:01 -> 0:20 must NOT fake 5 seconds.
      player.emitPosition(const Duration(seconds: 1));
      await Future<void>.delayed(Duration.zero);
      await handler.seek(const Duration(seconds: 20));
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, isEmpty);

      // 3. Pause at +2s active listen (total 3s), resume, and listen +1s -> 4s total, not yet 5s.
      player.emitPosition(const Duration(seconds: 21));
      await Future<void>.delayed(Duration.zero);
      player.emitPosition(const Duration(seconds: 22));
      await Future<void>.delayed(Duration.zero);
      await handler.pause();
      await Future<void>.delayed(Duration.zero);
      await handler.play();
      await Future<void>.delayed(Duration.zero);
      player.emitPosition(const Duration(seconds: 23));
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, isEmpty);

      // Next 1s reaches 5s active listening -> increments playCount ONCE.
      player.emitPosition(const Duration(seconds: 24));
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, <int>[102]);

      // Subsequent ticks do not double-count inside the same play session.
      player.emitPosition(const Duration(seconds: 25));
      await Future<void>.delayed(Duration.zero);
      expect(countedTrackIds, <int>[102]);

      // 4. Repeat-One loop resets accumulator so another 5s+ play counts cleanly.
      await handler.setRepeatMode(AudioServiceRepeatMode.one);
      player.emitCompleted();
      await Future<void>.delayed(Duration.zero);
      await player.play();
      await Future<void>.delayed(Duration.zero);
      for (int sec = 1; sec <= 5; sec++) {
        player.emitPosition(Duration(seconds: sec));
        await Future<void>.delayed(Duration.zero);
      }
      expect(countedTrackIds, <int>[102, 102]);
    },
  );

  test(
    'speculative prewarm pauses while active track is buffering and resumes once ready',
    () async {
      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final _FakeStreamResolver resolver = _FakeStreamResolver();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: resolver,
        playerAdapter: player,
      );
      addTearDown(handler.dispose);

      const PlayableTrack active = PlayableTrack(
        trackId: 201,
        title: 'Active Song',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-201',
        sourceType: TrackSourceTypes.online,
        sourceProvider: OnlineSourceProviders.jiosaavn,
        sourceUrl: 'enc-201',
      );
      const PlayableTrack warm = PlayableTrack(
        trackId: 202,
        title: 'Warm Song',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-202',
        sourceType: TrackSourceTypes.online,
        sourceProvider: OnlineSourceProviders.jiosaavn,
        sourceUrl: 'enc-202',
      );

      await handler.playTracks(<PlayableTrack>[active]);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      resolver.resolvedTrackSources.clear();

      // Simulate active track buffering -> prewarm must yield bandwidth cleanly.
      player.emitProcessingState(FluteProcessingState.buffering);
      await Future<void>.delayed(Duration.zero);

      handler.prewarmTracks(const <PlayableTrack>[warm], maxCount: 2);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(resolver.resolvedTrackSources, isNot(contains('drive-202')));

      // Transition back to ready -> queued prewarm drains immediately.
      player.emitProcessingState(FluteProcessingState.ready);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(resolver.resolvedTrackSources, contains('drive-202'));
    },
  );

  test(
    'onTaskRemoved stops active playback immediately, aborts mid-load resolution, and blocks post-swipe connectivity auto-resume',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      // 1. Active playback stops immediately and enters idle state on onTaskRemoved().
      final _FakePlayerAdapter player = _FakePlayerAdapter();
      final _FakeStreamResolver resolver = _FakeStreamResolver();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: resolver,
        playerAdapter: player,
      );
      addTearDown(handler.dispose);

      const PlayableTrack playingTrack = PlayableTrack(
        trackId: 301,
        title: 'Running Track',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-301',
        sourceType: TrackSourceTypes.online,
        sourceProvider: OnlineSourceProviders.jiosaavn,
        sourceUrl: 'enc-301',
      );
      await handler.playTracks(<PlayableTrack>[playingTrack], seedRelatedRadio: false);
      expect(handler.currentSnapshot.isPlaying, isTrue);

      await handler.onTaskRemoved();
      expect(player.playing, isFalse);
      expect(player.stopCalls, greaterThanOrEqualTo(1));
      expect(handler.currentSnapshot.isPlaying, isFalse);
      expect(handler.currentSnapshot.processingState, FluteProcessingState.idle);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      expect(handler.playbackState.value.playing, isFalse);

      // 2. Mid-resolution load aborts cleanly when onTaskRemoved() fires before stream resolves.
      final Completer<CloudStreamSource> slowResolve =
          Completer<CloudStreamSource>();
      resolver.customTrackStreams['drive-302'] = () => slowResolve.future;
      const PlayableTrack loadingTrack = PlayableTrack(
        trackId: 302,
        title: 'Loading Track',
        cloudType: CloudProviderType.googleDrive,
        remoteFileId: 'drive-302',
        sourceType: TrackSourceTypes.online,
        sourceProvider: OnlineSourceProviders.jiosaavn,
        sourceUrl: 'enc-302',
      );
      final int loadsBefore = player.loadCalls.length;
      final Future<void> pendingPlay = handler.playTracks(
        <PlayableTrack>[loadingTrack],
        seedRelatedRadio: false,
      );
      await Future<void>.delayed(Duration.zero);

      await handler.onTaskRemoved();
      slowResolve.complete(
        CloudStreamSource(streamUri: Uri.https('example.test', '/late-302.mp4')),
      );
      await pendingPlay;

      expect(player.loadCalls.length, loadsBefore);
      expect(player.playing, isFalse);
      expect(handler.currentSnapshot.isPlaying, isFalse);
      expect(handler.currentSnapshot.processingState, FluteProcessingState.idle);

      // 3. Connectivity recovery (offline -> online) after onTaskRemoved() must NOT auto-resume.
      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final _ToggleConnectivityService conn = _ToggleConnectivityService();
      addTearDown(conn.dispose);
      final _FakePlayerAdapter containerPlayer = _FakePlayerAdapter();
      addTearDown(containerPlayer.dispose);
      final _FakeStreamResolver containerResolver = _FakeStreamResolver();
      final ProviderContainer container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cloudProviderRegistryProvider.overrideWithValue(
            CloudProviderRegistry(const <CloudStorageProvider>[]),
          ),
          secureStorageServiceProvider.overrideWithValue(_InMemSecureStorage()),
          connectivityServiceProvider.overrideWithValue(conn),
          streamSourceResolverProvider.overrideWithValue(containerResolver),
          audioPlayerAdapterOverrideProvider.overrideWithValue(containerPlayer),
          audioDeviceEventsOverrideProvider.overrideWithValue(
            const Stream<String>.empty(),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.read(connectivityControllerProvider);
      final FluteAudioHandler wiredHandler = container.read(audioHandlerProvider);
      await wiredHandler.playTracks(
        <PlayableTrack>[playingTrack],
        seedRelatedRadio: false,
      );
      final int playsBeforeSwipe = containerPlayer.playCalls;
      await wiredHandler.onTaskRemoved();

      conn.emit(false);
      await Future<void>.delayed(Duration.zero);
      conn.emit(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(containerPlayer.playCalls, playsBeforeSwipe);
      expect(containerPlayer.playing, isFalse);
      expect(wiredHandler.currentSnapshot.isPlaying, isFalse);
    },
  );
}

class _ToggleConnectivityService implements ConnectivityService {
  final StreamController<bool> _ctrl = StreamController<bool>.broadcast();
  bool _online = true;

  void emit(bool online) {
    _online = online;
    if (!_ctrl.isClosed) {
      _ctrl.add(online);
    }
  }

  @override
  Future<bool> checkOnline() async => _online;

  @override
  Stream<bool> get onStatusChanged => _ctrl.stream;

  @override
  void dispose() => _ctrl.close();
}

class _InMemSecureStorage implements SecureStorageService {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<void> clearAll() async => _values.clear();

  @override
  Future<void> delete({required String key}) async => _values.remove(key);

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String value}) async =>
      _values[key] = value;
}

class _DelayedPlayPausePlayer extends _FakePlayerAdapter {
  Completer<void>? playCompleter;
  Completer<void>? pauseCompleter;

  void emitPlayingEcho(bool value) => _playingCtrl.add(value);

  @override
  Future<void> play() async {
    final Completer<void>? pending = playCompleter;
    if (pending != null) {
      await pending.future;
    }
    await super.play();
  }

  @override
  Future<void> pause() async {
    final Completer<void>? pending = pauseCompleter;
    if (pending != null) {
      await pending.future;
    }
    await super.pause();
  }
}

class _StubStepFailPlayer extends _FakePlayerAdapter {
  _StubStepFailPlayer({required this.failHostsContaining});

  final String failHostsContaining;
  bool failAll = false;
  int remainingNetworkDrops = 0;
  Duration? lastInitialPosition;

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
    lastInitialPosition = initialPosition;
    if (remainingNetworkDrops > 0) {
      remainingNetworkDrops -= 1;
      throw const AudioPlayerError(
        message: 'SocketException: Network unreachable',
      );
    }
    if (failAll || uri.toString().contains(failHostsContaining)) {
      throw const AudioPlayerError(message: 'Source error (CDN 502)');
    }
    return super.setAuthenticatedSource(
      uri,
      headers,
      tag: tag,
      initialPosition: initialPosition,
      byteStreamFactory: byteStreamFactory,
      contentLength: contentLength,
      contentType: contentType,
    );
  }
}
