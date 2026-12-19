import '../../online_music/track_language_detector.dart';
import '../database/app_database.dart';

/// Fast, local taste summary derived only from the user's Drift metadata.
/// It holds no network state and never persists audio content.
class UserTasteProfile {
  const UserTasteProfile({
    required this.hasSavedTracks,
    required this.topArtists,
    required this.preferredLanguages,
    this.artistsByLanguage = const <String, List<String>>{},
  });

  final bool hasSavedTracks;
  final List<String> topArtists;
  final List<String> preferredLanguages;
  final Map<String, List<String>> artistsByLanguage;

  bool get isNewListener => !hasSavedTracks;
  String? get primaryArtist => topArtists.firstOrNull;

  /// Returns top artists from user history whose saved tracks match [language].
  List<String> topArtistsForLanguage(String language) {
    final String normalized = TrackLanguageDetector.normalizeLanguage(language);
    if (normalized.isEmpty) {
      return topArtists;
    }
    return artistsByLanguage[normalized] ?? const <String>[];
  }

  factory UserTasteProfile.fromTracks(Iterable<Track> source) {
    final List<Track> tracks = source
        .where((Track track) => !track.excludedFromTaste)
        .toList(growable: false);
    final Map<String, int> artistScores = <String, int>{};
    final Map<String, int> languageScores = <String, int>{};
    final Map<String, Map<String, int>> langArtistScores =
        <String, Map<String, int>>{};

    for (final Track track in tracks) {
      final String artist = track.artist?.trim() ?? '';
      final String language = TrackLanguageDetector.detect(
        title: track.title,
        artist: track.artist,
        album: track.album,
        fallbackLatinToEnglish: true,
      );
      if (artist.isNotEmpty) {
        final int weight = 1 + track.playCount * 3 + (track.isFavorite ? 5 : 0);
        artistScores.update(
          artist,
          (int score) => score + weight,
          ifAbsent: () => weight,
        );
        if (language.isNotEmpty) {
          final Map<String, int> byLang = langArtistScores.putIfAbsent(
            language,
            () => <String, int>{},
          );
          byLang.update(
            artist,
            (int score) => score + weight,
            ifAbsent: () => weight,
          );
        }
      }
      if (language.isNotEmpty) {
        languageScores.update(
          language,
          (int score) => score + 1 + track.playCount,
          ifAbsent: () => 1 + track.playCount,
        );
      }
    }

    final List<String> artists = artistScores.keys.toList()
      ..sort(
        (String a, String b) => artistScores[b]!.compareTo(artistScores[a]!),
      );
    final List<String> languages = languageScores.keys.toList()
      ..sort(
        (String a, String b) =>
            languageScores[b]!.compareTo(languageScores[a]!),
      );
    final Map<String, List<String>> resolvedByLang = <String, List<String>>{
      for (final MapEntry<String, Map<String, int>> entry
          in langArtistScores.entries)
        entry.key: List<String>.unmodifiable(
          (entry.value.keys.toList()..sort(
                (String a, String b) =>
                    entry.value[b]!.compareTo(entry.value[a]!),
              ))
              .take(5),
        ),
    };

    return UserTasteProfile(
      hasSavedTracks: source.isNotEmpty,
      topArtists: List<String>.unmodifiable(artists.take(5)),
      preferredLanguages: List<String>.unmodifiable(languages.take(3)),
      artistsByLanguage: Map<String, List<String>>.unmodifiable(resolvedByLang),
    );
  }

  static String inferLanguage(String text) => TrackLanguageDetector.detect(
    title: text,
    fallbackLatinToEnglish: true,
  );

  static String inferMood(String text) {
    final String value = text.toLowerCase();
    if (RegExp(r'party|dance|celebration|club|wedding').hasMatch(value)) {
      return 'upbeat party';
    }
    if (RegExp(r'romantic|love|heart|melody|soulful').hasMatch(value)) {
      return 'romantic soulful';
    }
    if (RegExp(r'chill|lofi|lo-fi|rain|night|acoustic').hasMatch(value)) {
      return 'chill mellow';
    }
    if (RegExp(r'mass|power|energetic|workout|anthem').hasMatch(value)) {
      return 'energetic mass';
    }
    if (RegExp(r'classic|old|retro|evergreen').hasMatch(value)) {
      return 'classic evergreen';
    }
    if (RegExp(r'instrumental|bgm|score|theme').hasMatch(value)) {
      return 'instrumental film score';
    }
    return 'popular studio hits';
  }
}
