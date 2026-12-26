import 'package:flutter/foundation.dart';

import 'online_music_models.dart';
import 'track_language_detector.dart';

/// High-level query intent inferred before retrieval and re-ranking.
enum SearchQueryIntent {
  /// Specific song, artist, album/movie, or combined `song + artist` lookup.
  focusedEntity,

  /// Mood, activity, genre, era, or language discovery query (e.g. `"chill"`,
  /// `"late night"`, `"tamil melody"`, `"90s hindi"`, `"study lofi"`).
  exploratoryVibe,

  /// Multi-word remembered lyric phrase (`>= 3` words) without an obvious
  /// entity title.
  lyricSnippet,

  /// Short partial live-typing query (`2..6` chars).
  prefixInstant,
}

/// On-device listener affinity profile derived from local playback counts,
/// Favorites, saved playlists, and recent listens (zero DB migration).
@immutable
class SearchPersonalProfile {
  /// Creates a [SearchPersonalProfile].
  const SearchPersonalProfile({
    this.artistAffinity = const <String, double>{},
    this.savedTrackKeys = const <String>{},
    this.languageAffinity = const <String, double>{},
  });

  static const SearchPersonalProfile empty = SearchPersonalProfile();

  /// Normalized primary artist -> affinity weight in `0.0..1.0`.
  final Map<String, double> artistAffinity;

  /// Canonical `title::artist` keys saved or frequently played on this device.
  final Set<String> savedTrackKeys;

  /// Normalized language label (e.g. `'Tamil'`, `'Hindi'`, `'English'`) -> `0.0..1.0`.
  final Map<String, double> languageAffinity;

  bool get isEmpty =>
      artistAffinity.isEmpty &&
      savedTrackKeys.isEmpty &&
      languageAffinity.isEmpty;

  /// Computes a bounded personalization tie-breaker (`0..65`) so favorite
  /// artists and saved songs rise cleanly without overriding relevance.
  int affinityScore(OnlineTrackResult track) {
    if (isEmpty) {
      return 0;
    }
    int boost = 0;

    if (artistAffinity.isNotEmpty) {
      final String rawArtist = (track.artist ?? '')
          .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
          .trim();
      if (rawArtist.isNotEmpty) {
        double bestArtistWeight = 0.0;
        for (final String part in rawArtist.split(
          RegExp(
            r'\s*[,&]\s*|\s+(?:feat\.?|ft\.?|with)\s+',
            caseSensitive: false,
          ),
        )) {
          final String normPart = SearchQueryAnalyzer.normalizeRich(part);
          final double? w = artistAffinity[normPart];
          if (w != null && w > bestArtistWeight) {
            bestArtistWeight = w;
          }
        }
        if (bestArtistWeight > 0) {
          boost += (bestArtistWeight.clamp(0.0, 1.0) * 35).round();
        }
      }
    }

    if (savedTrackKeys.isNotEmpty) {
      final String trackKey = SearchQueryAnalyzer.canonicalTrackKey(
        track.title,
        track.artist,
      );
      if (trackKey.isNotEmpty && savedTrackKeys.contains(trackKey)) {
        boost += 20;
      }
    }

    if (languageAffinity.isNotEmpty) {
      final String detectedLang = TrackLanguageDetector.detect(
        explicitLanguage: track.language,
        title: track.title,
        artist: track.artist,
        album: track.album,
      );
      final double? langWeight = languageAffinity[detectedLang];
      if (langWeight != null && langWeight > 0) {
        boost += (langWeight.clamp(0.0, 1.0) * 10).round();
      }
    }

    return boost.clamp(0, 65);
  }
}

/// Output of [SearchQueryAnalyzer.analyze].
@immutable
class AnalyzedSearchQuery {
  /// Creates an [AnalyzedSearchQuery].
  const AnalyzedSearchQuery({
    required this.raw,
    required this.normalized,
    required this.phonetic,
    required this.meaningfulTokens,
    required this.phoneticTokens,
    required this.intent,
    this.detectedLanguage,
    this.isExplicitVariantRequest = false,
  });

  final String raw;
  final String normalized;
  final String phonetic;
  final List<String> meaningfulTokens;
  final List<String> phoneticTokens;
  final SearchQueryIntent intent;
  final String? detectedLanguage;
  final bool isExplicitVariantRequest;
}

/// Pure-Dart Spotify-style query understanding, diacritic & phonetic normalization,
/// glued-token splitting, and 4-way intent classifier.
abstract final class SearchQueryAnalyzer {
  static final RegExp _apostrophes = RegExp(r"[\'’`ʼ]");
  static final RegExp _nonAlnum = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static final RegExp _multiSpace = RegExp(r'\s+');
  static final RegExp _dottedInitials = RegExp(
    r'\b([a-z])\s*\.\s*([a-z])\b\.?',
    caseSensitive: false,
  );
  static final RegExp _explicitVariantPattern = RegExp(
    r'\b(remix|slowed|reverb|lofi|lo\s*[-]?\s*fi|cover|karaoke|instrumental|8d|16d|sped\s*up|speed\s*up|nightcore|live|unplugged|acoustic|mashup|bgm)\b',
    caseSensitive: false,
  );
  static final RegExp _eraPattern = RegExp(
    r'^(?:19|20)?[0-9]0s$',
    caseSensitive: false,
  );

  static const Map<String, String> _diacriticsMap = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'ā': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ī': 'i',
    'ı': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ø': 'o',
    'ō': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ū': 'u',
    'ñ': 'n',
    'ç': 'c',
    'ş': 's',
    'ğ': 'g',
    'ý': 'y',
    'ÿ': 'y',
  };

  static const Map<String, String> _gluedCompoundExpansions = <String, String>{
    'arrahman': 'ar rahman',
    'theweeknd': 'the weeknd',
    'edsheeran': 'ed sheeran',
    'billieeilish': 'billie eilish',
    'arijitsingh': 'arijit singh',
    'anirudhravichander': 'anirudh ravichander',
    'shreyaghoshal': 'shreya ghoshal',
    'harrisjayaraj': 'harris jayaraj',
    'yuvanshankarraja': 'yuvan shankar raja',
    'diljitdosanjh': 'diljit dosanjh',
    'taylorswift': 'taylor swift',
    'brunomars': 'bruno mars',
    'justinbieber': 'justin bieber',
    'sabrinacarpenter': 'sabrina carpenter',
    'badbunny': 'bad bunny',
    'alishagill': 'shae gill',
    'alisehti': 'ali sethi',
    'alisethi': 'ali sethi',
    'anuvjain': 'anuv jain',
    'apdhillon': 'ap dhillon',
    'honeysingh': 'honey singh',
    'sidhusmoosewala': 'sidhu moose wala',
    'atifaslam': 'atif aslam',
    'sonunigam': 'sonu nigam',
    'kschithra': 'ks chithra',
    'spbalasubrahmanyam': 'sp balasubrahmanyam',
  };

  static const Set<String> _vibeCoreTokens = <String>{
    'chill',
    'sad',
    'workout',
    'gym',
    'melody',
    'romantic',
    'love',
    'party',
    'lofi',
    'focus',
    'study',
    'sleep',
    'rain',
    'phonk',
    'retro',
    'classic',
    'evergreen',
    'bgm',
    'instrumental',
    'meditation',
    'ambient',
    'drive',
    'roadtrip',
    'morning',
    'night',
    'midnight',
    'vibe',
    'vibes',
    'mood',
    'acoustic',
    'unplugged',
    'energetic',
    'mass',
    'dance',
    'bollywood',
    'kollywood',
    'tollywood',
    'pop',
    'rock',
    'indie',
    'edm',
    'hiphop',
    'rap',
    'jazz',
    'devotional',
    'classical',
  };

  static const Set<String> _vibeModifierTokens = <String>{
    'late',
    'deep',
    'soft',
    'upbeat',
    'fast',
    'slow',
    'happy',
    'broken',
    'heartbreak',
    'road',
    'trip',
    'top',
    'best',
    'trending',
    'old',
    'new',
    'latest',
    'song',
    'songs',
    'hit',
    'hits',
    'music',
    'track',
    'tracks',
    'playlist',
    'mix',
    'mixes',
    '2024',
    '2025',
    '2026',
  };

  static const Map<String, String> _languageTokens = <String, String>{
    'tamil': 'Tamil',
    'hindi': 'Hindi',
    'english': 'English',
    'telugu': 'Telugu',
    'malayalam': 'Malayalam',
    'kannada': 'Kannada',
    'punjabi': 'Punjabi',
    'kpop': 'K-Pop',
  };

  static const Set<String> _stopWords = <String>{
    'a',
    'an',
    'the',
    'of',
    'in',
    'on',
    'at',
    'by',
    'for',
    'to',
    'and',
    'or',
    'song',
    'songs',
    'music',
    'audio',
    'mp3',
    'video',
    'official',
    'lyric',
    'lyrics',
    'full',
    'hd',
    '4k',
    'new',
    'latest',
  };

  /// Strips diacritics (`é->e`), apostrophes, dotted initials (`A.R.` -> `ar`),
  /// splits known glued artist compounds, and normalizes to clean tokens.
  static String normalizeRich(String input) {
    if (input.isEmpty) {
      return '';
    }
    final StringBuffer folded = StringBuffer();
    final String lower = input.toLowerCase();
    for (int i = 0; i < lower.length; i++) {
      final String ch = lower[i];
      folded.write(_diacriticsMap[ch] ?? ch);
    }
    String text = folded.toString();
    text = text.replaceAll(_dottedInitials, r'$1$2 ');
    text = text.replaceAll(_apostrophes, '');
    text = text.replaceAll(_nonAlnum, ' ').replaceAll(_multiSpace, ' ').trim();
    if (text.isEmpty) {
      return '';
    }
    final List<String> expanded = <String>[];
    for (final String token in text.split(' ')) {
      final String? split = _gluedCompoundExpansions[token];
      if (split != null) {
        expanded.addAll(split.split(' '));
      } else {
        expanded.add(token);
      }
    }
    return expanded.join(' ');
  }

  /// Secondary phonetic / transliteration key equating common Indian & global
  /// spelling variations (`kadhal`~`kadal`, `aashiqui`~`ashiqui`, `munbe vaa`~`munbe va`).
  static String phoneticKey(String input) {
    final String norm = normalizeRich(input);
    if (norm.isEmpty) {
      return '';
    }
    final List<String> out = <String>[];
    for (final String token in norm.split(' ')) {
      if (token.isEmpty) continue;
      String p = token;
      p = p.replaceAll('ph', 'f');
      p = p.replaceAll('kh', 'k');
      p = p.replaceAll('gh', 'g');
      p = p.replaceAll('th', 't');
      p = p.replaceAll('dh', 'd');
      p = p.replaceAll('bh', 'b');
      p = p.replaceAll('sh', 's');
      p = p.replaceAll('ck', 'k');
      p = p.replaceAll('qu', 'k');
      p = p.replaceAll('w', 'v');
      p = p.replaceAll('z', 'j');
      p = p.replaceAllMapped(RegExp(r'c([ei])'), (Match m) => 's${m[1]}');
      p = p.replaceAll('c', 'k');
      p = p.replaceAll(RegExp(r'a+'), 'a');
      p = p.replaceAll(RegExp(r'(?:ee|ii|ie)+'), 'i');
      p = p.replaceAll(RegExp(r'(?:oo|uu)+'), 'u');
      p = p.replaceAll(RegExp(r'([a-z])\1+'), r'$1');
      if (p.isNotEmpty) {
        out.add(p);
      }
    }
    return out.join(' ');
  }

  /// Canonical `cleanTitle::primaryArtist` key for click-through & saved matching.
  static String canonicalTrackKey(String title, String? artist) {
    final String cleanTitle = normalizeRich(
      title.replaceAll(
        RegExp(
          r'\s*[\(\[][^)\]]*(official|lyric|lyrics|audio|video|from|hd|4k|full|remaster|feat\.?|ft\.?)[^)\]]*[\)\]]',
          caseSensitive: false,
        ),
        ' ',
      ),
    );
    final String rawArtist = (artist ?? '')
        .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
        .split(RegExp(r'[,&]'))
        .first
        .trim();
    final String cleanArtist = normalizeRich(rawArtist);
    if (cleanTitle.isEmpty) {
      return '';
    }
    if (cleanArtist.isEmpty) {
      return cleanTitle;
    }
    return '$cleanTitle::$cleanArtist';
  }

  /// Analyzes [rawQuery] into normalized forms, phonetic keys, language hints,
  /// and one of the 4 [SearchQueryIntent] modes.
  static AnalyzedSearchQuery analyze(String rawQuery) {
    final String trimmed = rawQuery.trim();
    final String norm = normalizeRich(trimmed);
    if (norm.isEmpty) {
      return AnalyzedSearchQuery(
        raw: trimmed,
        normalized: '',
        phonetic: '',
        meaningfulTokens: const <String>[],
        phoneticTokens: const <String>[],
        intent: SearchQueryIntent.focusedEntity,
      );
    }

    final List<String> allTokens = norm
        .split(' ')
        .where((String t) => t.isNotEmpty)
        .toList(growable: false);
    final List<String> meaningful = allTokens
        .where((String t) => !_stopWords.contains(t))
        .toList(growable: false);
    final List<String> effectiveTokens = meaningful.isNotEmpty
        ? meaningful
        : allTokens;

    final String phonetic = phoneticKey(norm);
    final List<String> phoneticTokens = phonetic
        .split(' ')
        .where((String t) => t.isNotEmpty)
        .toList(growable: false);

    String? detectedLang;
    for (final String token in allTokens) {
      final String? lang = _languageTokens[token];
      if (lang != null) {
        detectedLang = lang;
        break;
      }
    }

    final bool isExploratory = _isExploratoryVibeQuery(allTokens);
    final bool hasVariant = _explicitVariantPattern.hasMatch(trimmed);

    final SearchQueryIntent intent;
    if (isExploratory) {
      intent = SearchQueryIntent.exploratoryVibe;
    } else if (effectiveTokens.length == 1 &&
        effectiveTokens.first.length <= 6 &&
        norm.length <= 6) {
      intent = SearchQueryIntent.prefixInstant;
    } else if (allTokens.length >= 3 && trimmed.length >= 14) {
      intent = SearchQueryIntent.lyricSnippet;
    } else {
      intent = SearchQueryIntent.focusedEntity;
    }

    return AnalyzedSearchQuery(
      raw: trimmed,
      normalized: norm,
      phonetic: phonetic,
      meaningfulTokens: List<String>.unmodifiable(effectiveTokens),
      phoneticTokens: List<String>.unmodifiable(phoneticTokens),
      intent: intent,
      detectedLanguage: detectedLang,
      isExplicitVariantRequest: hasVariant,
    );
  }

  static bool _isExploratoryVibeQuery(List<String> tokens) {
    if (tokens.isEmpty) {
      return false;
    }
    bool hasCoreVibeOrEra = false;
    for (final String t in tokens) {
      if (_vibeCoreTokens.contains(t) ||
          _languageTokens.containsKey(t) ||
          _eraPattern.hasMatch(t)) {
        hasCoreVibeOrEra = true;
        continue;
      }
      if (_vibeModifierTokens.contains(t)) {
        continue;
      }
      return false;
    }
    return hasCoreVibeOrEra;
  }
}
