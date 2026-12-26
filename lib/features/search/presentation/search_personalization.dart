import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/search_click_learning_service.dart';
import '../../../online_music/online_music.dart';
import '../../../online_music/track_language_detector.dart';

export '../../../online_music/online_music.dart' show SearchPersonalProfile;

/// Builds a bounded on-device listener affinity profile for [accountId]
/// directly from local Favorites, play counts, and recent listens.
final searchPersonalProfileProvider =
    Provider.family<SearchPersonalProfile, int>((Ref ref, int accountId) {
      final List<Track> tracks =
          ref.watch(allAccountTracksProvider(accountId)).value ??
          const <Track>[];
      if (tracks.isEmpty) {
        return SearchPersonalProfile.empty;
      }

      final DateTime now = DateTime.now();
      final Map<String, double> artistWeights = <String, double>{};
      final Set<String> savedTrackKeys = <String>{};
      final Map<String, double> langWeights = <String, double>{};

      for (final Track track in tracks) {
        final bool isRecent =
            track.lastPlayedAt != null &&
            now.difference(track.lastPlayedAt!).inDays <= 14;
        final double weight =
            (track.isFavorite ? 2.5 : 0.0) +
            math.min(track.playCount, 12) * 0.65 +
            (isRecent ? 1.5 : 0.4);
        if (weight <= 0) {
          continue;
        }

        if (track.isFavorite || track.playCount >= 2 || isRecent) {
          final String trackKey = SearchQueryAnalyzer.canonicalTrackKey(
            track.title,
            track.artist,
          );
          if (trackKey.isNotEmpty && savedTrackKeys.length < 40) {
            savedTrackKeys.add(trackKey);
          }
        }

        final String rawArtist = (track.artist ?? '')
            .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
            .trim();
        if (rawArtist.isNotEmpty) {
          for (final String part in rawArtist.split(
            RegExp(
              r'\s*[,&]\s*|\s+(?:feat\.?|ft\.?|with)\s+',
              caseSensitive: false,
            ),
          )) {
            final String normArtist = SearchQueryAnalyzer.normalizeRich(part);
            if (normArtist.isEmpty) {
              continue;
            }
            artistWeights[normArtist] =
                (artistWeights[normArtist] ?? 0.0) + weight;
          }
        }

        final String lang = TrackLanguageDetector.detect(
          title: track.title,
          artist: track.artist,
          album: track.album,
        );
        if (lang.isNotEmpty) {
          langWeights[lang] = (langWeights[lang] ?? 0.0) + weight;
        }
      }

      final Map<String, double> normalizedArtists = _normalizeTopMap(
        artistWeights,
        limit: 40,
      );
      final Map<String, double> normalizedLanguages = _normalizeTopMap(
        langWeights,
        limit: 8,
      );

      return SearchPersonalProfile(
        artistAffinity: normalizedArtists,
        savedTrackKeys: Set<String>.unmodifiable(savedTrackKeys),
        languageAffinity: normalizedLanguages,
      );
    });

Map<String, double> _normalizeTopMap(
  Map<String, double> raw, {
  required int limit,
}) {
  if (raw.isEmpty) {
    return const <String, double>{};
  }
  final List<MapEntry<String, double>> sorted = raw.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final List<MapEntry<String, double>> top = sorted
      .take(limit)
      .toList(growable: false);
  final double maxVal = top.first.value;
  if (maxVal <= 0) {
    return const <String, double>{};
  }
  return Map<String, double>.unmodifiable(<String, double>{
    for (final MapEntry<String, double> entry in top)
      entry.key: (entry.value / maxVal).clamp(0.0, 1.0),
  });
}

/// Reactive facade over [SearchClickLearningService] for Search UI and
/// progressive search re-ranking.
class SearchClickLearningNotifier extends Notifier<Map<String, String>> {
  late SearchClickLearningService _service;
  void Function()? _listener;

  @override
  Map<String, String> build() {
    _service = ref.watch(searchClickLearningServiceProvider);
    void onUpdate() {
      if (ref.mounted) {
        state = _service.snapshot;
      }
    }

    _listener = onUpdate;
    _service.addListener(onUpdate);
    ref.onDispose(() {
      if (_listener != null) {
        _service.removeListener(_listener!);
        _listener = null;
      }
    });
    unawaited(_service.ensureLoaded());
    return _service.snapshot;
  }

  /// Notes a search result tap as pending until 5-second listen confirmation.
  void notePendingTap({
    required String query,
    required String remoteFileId,
    required String title,
    String? artist,
  }) {
    _service.notePendingTap(
      query: query,
      remoteFileId: remoteFileId,
      title: title,
      artist: artist,
    );
  }

  /// Commits a pending tap after engaged playback reaches 5 seconds.
  Future<void> confirmEngagedPlay(String remoteFileId) async {
    await _service.confirmEngagedPlay(remoteFileId);
    if (ref.mounted) {
      state = _service.snapshot;
    }
  }

  /// Looks up the strongest previously engaged track key for [rawQuery].
  String? bestLearnedKeyForQuery(String rawQuery) {
    return _service.bestLearnedKeyForQuery(rawQuery);
  }
}

/// Provides reactive engaged click-through search learning state.
final NotifierProvider<SearchClickLearningNotifier, Map<String, String>>
searchClickLearningProvider =
    NotifierProvider<SearchClickLearningNotifier, Map<String, String>>(
      SearchClickLearningNotifier.new,
    );
