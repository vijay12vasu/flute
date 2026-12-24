import 'package:flute/audio/audio_player_adapter.dart';
import 'package:flute/audio/flute_audio_handler.dart';
import 'package:flute/audio/playable_track.dart';
import 'package:flute/audio/playback_providers.dart';
import 'package:flute/audio/playback_snapshot.dart';
import 'package:flute/audio/stream_source_resolver.dart';
import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/database/playlist_repository.dart';
import 'package:flute/core/network/connectivity_service.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/providers/connectivity_providers.dart';
import 'package:flute/features/home/presentation/home_screen.dart';
import 'package:flute/features/playlists/presentation/playlist_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Resolver implements StreamSourceResolver {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PlayableTrack _track(int id, String remoteFileId, String title) =>
    PlayableTrack(
      trackId: id,
      cloudType: CloudProviderType.localDevice,
      remoteFileId: remoteFileId,
      title: title,
      artist: 'Test artist',
      album: 'Test album',
      durationMs: const Duration(minutes: 3).inMilliseconds,
    );

class _Player implements AudioPlayerAdapter {
  Duration currentPosition = Duration.zero;

  @override
  Stream<FluteProcessingState> get processingStateStream =>
      const Stream<FluteProcessingState>.empty();
  @override
  Stream<bool> get playingStream => const Stream<bool>.empty();
  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();
  @override
  Stream<Duration> get bufferedPositionStream => const Stream<Duration>.empty();
  @override
  Stream<Duration?> get durationStream => const Stream<Duration?>.empty();
  @override
  Stream<AudioPlayerError> get errorStream =>
      const Stream<AudioPlayerError>.empty();
  @override
  Duration get position => currentPosition;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  bool get playing => false;
  @override
  double get speed => 1;
  @override
  FluteProcessingState get processingState => FluteProcessingState.ready;
  @override
  Future<Duration?> setAuthenticatedSource(
    Uri uri,
    Map<String, String> headers, {
    Object? tag,
    Duration? initialPosition,
    Stream<List<int>> Function(int start, int end)? byteStreamFactory,
    int? contentLength,
    String? contentType,
  }) async => initialPosition;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async => currentPosition = position;
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> dispose() async {}
}

class _OfflineConnectivity implements ConnectivityService {
  @override
  Future<bool> checkOnline() async => false;

  @override
  void dispose() {}

  @override
  Stream<bool> get onStatusChanged => const Stream<bool>.empty();
}

class _TestPlaybackController extends PlaybackController {
  @override
  FlutePlaybackSnapshot build() => const FlutePlaybackSnapshot();

  @override
  Stream<void> get queueReplacedStream => const Stream<void>.empty();
}

void main() {
  test(
    'queue undo restores the exact queue, index, context, and position',
    () async {
      final _Player player = _Player();
      final FluteAudioHandler handler = FluteAudioHandler(
        streamResolver: _Resolver(),
        playerAdapter: player,
      );
      final List<PlayableTrack> previousQueue = <PlayableTrack>[
        _track(1, 'a', 'Track A'),
        _track(2, 'b', 'Track B'),
        _track(3, 'c', 'Track C'),
      ];
      player.currentPosition = const Duration(seconds: 37);
      await handler.switchToQueueSnapshot(
        queue: previousQueue,
        currentIndex: 1,
        position: const Duration(seconds: 37),
        queueContextId: 'playlist:old',
        autoPlay: false,
      );

      await handler.playTracks(
        <PlayableTrack>[_track(4, 'new', 'New track')],
        queueContextId: 'search',
        isUserSelectedTrack: true,
      );
      expect(handler.currentSnapshot.queue.single.remoteFileId, 'new');

      expect(await handler.restorePreviousQueue(), isTrue);
      expect(
        handler.currentSnapshot.queue.map((PlayableTrack t) => t.remoteFileId),
        <String>['a', 'b', 'c'],
      );
      expect(handler.currentSnapshot.currentIndex, 1);
      expect(handler.currentSnapshot.position, const Duration(seconds: 37));
      expect(handler.currentSnapshot.activeQueueContextId, 'playlist:old');
      await handler.dispose();
    },
  );

  testWidgets('Home removes Listening History button cleanly at 360x640', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final CloudAccount account = CloudAccount(
      id: 5,
      cloudType: CloudProviderType.localDevice,
      accountEmail: 'guest@flute.local',
      isActive: true,
      createdAt: DateTime.utc(2026),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playlistsStreamProvider.overrideWith(
            (Ref ref) =>
                Stream<List<PlaylistSummary>>.value(const <PlaylistSummary>[]),
          ),
          allAccountTracksProvider(account.id).overrideWith(
            (Ref ref) => Stream<List<Track>>.value(const <Track>[]),
          ),
          recentlyPlayedTracksProvider(account.id).overrideWith(
            (Ref ref) => Stream<List<Track>>.value(const <Track>[]),
          ),
          mostPlayedTracksProvider(account.id).overrideWith(
            (Ref ref) => Stream<List<Track>>.value(const <Track>[]),
          ),
          connectivityServiceProvider.overrideWithValue(
            _OfflineConnectivity(),
          ),
          playbackControllerProvider.overrideWith(_TestPlaybackController.new),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: HomeScreen(
              account: account,
              onOpenSearch: () {},
              onOpenPlaylists: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Listening History'), findsNothing);
    expect(find.text('Listening History'), findsNothing);
    expect(find.byTooltip('Account & Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
