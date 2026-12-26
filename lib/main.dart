import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'audio/flute_audio_handler.dart';
import 'audio/playable_track.dart';
import 'audio/playback_providers.dart';
import 'audio/playback_snapshot.dart';
import 'audio/stream_source_resolver.dart';
import 'core/config/app_config.dart';
import 'core/database/app_database.dart';
import 'core/database/library_repository.dart';
import 'core/database/playback_state_repository.dart';
import 'core/services/user_taste_profile_service.dart';
import 'online_music/online_music_models.dart';
import 'online_music/online_music_provider.dart';
import 'online_music/track_language_detector.dart';
import 'stream_links/stream_link_models.dart';
import 'core/providers/app_providers.dart';
import 'core/theme/aurora_theme.dart';
import 'features/onboarding/presentation/flute_root_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache
    ..maximumSize = 180
    ..maximumSizeBytes = 100 << 20;
  final AudioSession audioSession = await AudioSession.instance;
  await audioSession.configure(const AudioSessionConfiguration.music());
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    ),
  );

  late final FluteAudioHandler initializedHandler;
  final ProviderContainer container = ProviderContainer(
    overrides: [
      audioHandlerProvider.overrideWith((Ref ref) {
        ref.onDispose(initializedHandler.dispose);
        return initializedHandler;
      }),
    ],
  );

  final StreamSourceResolver resolver = container.read(
    streamSourceResolverProvider,
  );
  final LibraryRepository libraryRepo = container.read(
    libraryRepositoryProvider,
  );
  final PlaybackStateRepository stateRepo = container.read(
    playbackStateRepositoryProvider,
  );
  initializedHandler = await _initAudioHandler(
    resolver,
    libraryRepo: libraryRepo,
    stateRepo: stateRepo,
    onlineProvider: container.read(onlineMusicProvider),
  );

  runApp(
    UncontrolledProviderScope(container: container, child: const FluteApp()),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_restoreSavedPlayback(stateRepo, initializedHandler));
  });
}

Future<List<PlayableTrack>> _buildRelatedRadioTracks(
  LibraryRepository libraryRepo,
  OnlineMusicProvider provider,
  List<PlayableTrack> seeds,
) async {
  if (provider is! RadioCapableOnlineMusicProvider) {
    return const <PlayableTrack>[];
  }
  final RadioCapableOnlineMusicProvider radioProvider =
      provider as RadioCapableOnlineMusicProvider;
  final List<PlayableTrack> result = <PlayableTrack>[];
  final CloudAccount? account = await libraryRepo.getAnyActiveAccount();
  final UserTasteProfile profile = account == null
      ? const UserTasteProfile(
          hasSavedTracks: false,
          topArtists: <String>[],
          preferredLanguages: <String>[],
        )
      : UserTasteProfile.fromTracks(
          await libraryRepo.getAllAccountTracks(account.id),
        );
  final Set<String> seen = <String>{
    for (final PlayableTrack seed in seeds)
      '${seed.title.toLowerCase()}|${(seed.artist ?? '').toLowerCase()}',
  };
  for (final PlayableTrack seed in seeds.reversed.take(3)) {
    try {
      final String seedLang = TrackLanguageDetector.detect(
        explicitLanguage: seed.language,
        title: seed.title,
        artist: seed.artist,
        album: seed.album,
      );
      final List<OnlineTrackResult> candidates = await radioProvider
          .buildTasteRadioQueue(
            OnlineTrackResult(
              providerId: seed.sourceProvider ?? OnlineSourceProviders.jiosaavn,
              remoteId: seed.remoteFileId,
              title: seed.title,
              encryptedMediaUrl: seed.sourceUrl ?? '',
              durationMs: seed.durationMs,
              artist: seed.artist,
              album: seed.album,
              artworkUrl: seed.artworkUrl,
              language: seed.language,
            ),
            limit: 20,
            tasteArtists: seedLang.isNotEmpty
                ? profile.topArtistsForLanguage(seedLang)
                : profile.topArtists,
            preferredLanguages: seedLang.isNotEmpty
                ? <String>[seedLang]
                : profile.preferredLanguages,
          );
      for (final OnlineTrackResult candidate in candidates) {
        final String key =
            '${candidate.title.toLowerCase()}|${(candidate.artist ?? '').toLowerCase()}';
        if (!seen.add(key)) continue;
        result.add(
          PlayableTrack(
            trackId: -((candidate.remoteId.hashCode.abs() % 100000000) + 1),
            cloudType: seed.cloudType,
            remoteFileId: LibraryRepository.onlineRemoteFileId(candidate),
            title: candidate.title,
            artist: candidate.artist,
            album: candidate.album,
            durationMs: candidate.durationMs,
            mimeType: 'audio/mp4',
            sourceType: TrackSourceTypes.online,
            sourceProvider: candidate.providerId,
            sourceUrl: candidate.encryptedMediaUrl,
            artworkUrl: candidate.artworkUrl,
            language: candidate.language,
          ),
        );
      }
    } catch (_) {}
  }
  return result.take(20).toList(growable: false);
}

Future<void> _restoreSavedPlayback(
  PlaybackStateRepository stateRepo,
  FluteAudioHandler handler,
) async {
  final PersistedPlaybackState? saved = await stateRepo.loadState();
  if (saved == null) return;
  await handler.restoreSavedState(
    queue: saved.queue,
    currentIndex: saved.currentIndex,
    position: Duration(milliseconds: saved.positionMs),
    shuffleEnabled: saved.shuffleEnabled,
    repeatMode: saved.repeatMode,
  );
}

Future<FluteAudioHandler> _initAudioHandler(
  StreamSourceResolver resolver, {
  required LibraryRepository libraryRepo,
  required PlaybackStateRepository stateRepo,
  required OnlineMusicProvider onlineProvider,
}) async {
  FluteAudioHandler buildHandler() => FluteAudioHandler(
    streamResolver: resolver,
    onMissingTrack: (PlayableTrack track) => libraryRepo.deleteTrackByRemoteId(
      cloudType: track.cloudType,
      remoteFileId: track.remoteFileId,
    ),
    onTrackStarted: (PlayableTrack track) =>
        libraryRepo.recordTrackPlayed(track.trackId),
    onRelatedTracks: (List<PlayableTrack> seeds) =>
        _buildRelatedRadioTracks(libraryRepo, onlineProvider, seeds),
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

  try {
    return await AudioService.init<FluteAudioHandler>(
      builder: buildHandler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: '${AppConfig.packageId}.channel.audio',
        androidNotificationChannelName: 'Music Playback',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        androidNotificationClickStartsActivity: true,
        androidResumeOnClick: true,
        androidNotificationIcon: 'drawable/ic_launcher_monochrome',
        artDownscaleWidth: 512,
        artDownscaleHeight: 512,
      ),
    );
  } catch (_) {
    // Fallback for platforms or environments without background audio service.
    return buildHandler();
  }
}

/// Root widget for [AppConfig.appName].
class FluteApp extends ConsumerWidget {
  /// Creates an [FluteApp].
  const FluteApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemeSurfaceMode surfaceMode = ref.watch(themeSurfaceModeProvider);
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AuroraTheme.themeFor(surfaceMode),
      home: const FluteRootShell(),
    );
  }
}
