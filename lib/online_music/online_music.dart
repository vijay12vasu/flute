import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers/audio_quality_provider.dart';
import 'aggregated_music_provider.dart';
import 'audius/audius_music_provider.dart';
import 'deezer/deezer_music_provider.dart';
import 'itunes/itunes_music_provider.dart';
import 'jiosaavn/jiosaavn_music_provider.dart';
import 'lyrics/lrclib_lyrics_service.dart';
import 'musicbrainz/musicbrainz_provider.dart';
import 'newpipe/newpipe_music_provider.dart';
import 'online_music_provider.dart';
import 'youtube/youtube_online_music_provider.dart';
import 'ytmusic/yt_music_provider.dart';

export 'aggregated_music_provider.dart';
export 'lyrics/lrclib_lyrics_service.dart';
export 'online_music_models.dart';
export 'online_music_provider.dart';
export 'search_query_analyzer.dart';
export 'strict_query_relevance_filter.dart';

/// Provides the unified multi-source [OnlineMusicProvider] combining global
/// YouTube Music, Deezer, iTunes, JioSaavn, Audius, and MusicBrainz behind
/// original-first ranking and Duration+Artist audio locking.
final Provider<OnlineMusicProvider> onlineMusicProvider =
    Provider<OnlineMusicProvider>((Ref ref) {
      final JioSaavnMusicProvider jioSaavn = JioSaavnMusicProvider(
        urlReachableCheck: JioSaavnMusicProvider.defaultUrlReachableCheck,
      );
      final YouTubeOnlineMusicProvider youTube = YouTubeOnlineMusicProvider(
        qualityProvider: () => ref.read(audioQualityModeProvider),
      );
      final ITunesMusicProvider itunes = ITunesMusicProvider();
      final AudiusMusicProvider audius = AudiusMusicProvider();
      final YtMusicProvider ytMusic = YtMusicProvider();
      final DeezerMusicProvider deezer = DeezerMusicProvider();
      final MusicBrainzProvider musicBrainz = MusicBrainzProvider();
      final NewPipeMusicProvider newPipe = NewPipeMusicProvider();
      final AggregatedOnlineMusicProvider aggregated =
          AggregatedOnlineMusicProvider(
            jioSaavnProvider: jioSaavn,
            youTubeProvider: youTube,
            iTunesProvider: itunes,
            audiusProvider: audius,
            ytMusicProvider: ytMusic,
            deezerProvider: deezer,
            musicBrainzProvider: musicBrainz,
            newPipeProvider: newPipe,
            lyricsService: ref.watch(lrclibLyricsServiceProvider),
          );
      ref.onDispose(() {
        jioSaavn.close();
        itunes.close();
        audius.close();
        newPipe.clearCache();
        aggregated.close();
      });
      return aggregated;
    });

/// Provides the RAM-cached [LrclibLyricsService] for live synced lyrics.
final Provider<LrclibLyricsService> lrclibLyricsServiceProvider =
    Provider<LrclibLyricsService>((Ref ref) {
      final LrclibLyricsService service = LrclibLyricsService();
      ref.onDispose(service.close);
      return service;
    });
