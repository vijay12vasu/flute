/// Supported verification tiers for cross-provider playback failover.
enum TrackMatchTier { tier1HighConfidence, tier2BroadFallback }

/// Structured verification result returned by [VerifiedTrackMatcher.evaluate].
typedef TrackMatchEvaluation = ({
  TrackMatchTier tier,
  int score,
  int? durationDiffMs,
});

/// Two-tier metadata checks used before substituting an online audio source.
///
/// - **Tier 1 (High-Confidence Match):** strong normalized title match + artist
///   match (in `artist`/`uploader` or `title`) + duration within ±12 seconds (or
///   unknown/0 duration).
/// - **Tier 2 (Broad Official/Fallback Match):** core title tokens match +
///   artist token match anywhere in title/artist/album OR official/topic/label
///   upload, with duration tolerance widened to ±35 seconds.
/// - **Strict Variant Guard (All Tiers):** rejects unwanted variants (`cover`,
///   `remix`, `slowed`, `reverb`, `karaoke`, `8d`, `lofi`, `instrumental`,
///   `ringtone`, `status`, `shorts`, `mashup`, `live`) unless requested.
abstract final class VerifiedTrackMatcher {
  static const int tier1DurationToleranceMs = 12000;
  static const int tier2DurationToleranceMs = 35000;

  static final RegExp _words = RegExp(r'[\p{L}\p{N}\p{M}]+', unicode: true);
  static final RegExp _topicSuffix = RegExp(
    r'\s*[-–—]\s*topic\s*$',
    caseSensitive: false,
  );
  static final RegExp _artistSeparator = RegExp(
    r'\s*(?:,|&|/|;|\bfeat\.?\s|\bft\.?\s|\bfeaturing\s|\bwith\s|\bx\s)\s*',
    caseSensitive: false,
  );
  static final RegExp _segmentSeparator = RegExp(
    r'\s*\|\s*|\s+[-–—]\s+|\s*//\s*',
  );
  static final RegExp _fromQuoteClause = RegExp(
    r'''\bfrom\s+["'][^"']*["']''',
    caseSensitive: false,
  );
  static final RegExp _bracketedSegment = RegExp(r'\(([^)]*)\)|\[([^\]]*)\]');
  static final RegExp _trailingFeatClause = RegExp(
    r'(?:^|\s)(?:feat\.|ft\.|featuring\b)[^\-–—|(\[]*',
    caseSensitive: false,
  );
  static final RegExp _multiWordNoisePattern = RegExp(
    r'\b(?:official\s+(?:music\s+|lyric(?:s|al)?\s+)?(?:video|audio)|'
    r'(?:lyric|lyrics|lyrical)\s+video|'
    r'full\s+(?:video\s+|audio\s+)?song|'
    r'(?:video|audio)\s+song|'
    r'music\s+video|motion\s+poster|original\s+motion\s+picture\s+soundtrack)\b',
    caseSensitive: false,
  );
  static final RegExp _standaloneNoisePattern = RegExp(
    r'\b(?:lyrical|visualizer|4k|uhd|hd|hq)\b',
    caseSensitive: false,
  );
  static final RegExp _bracketNoiseKeywords = RegExp(
    r'\b(?:official|lyrical|lyric|lyrics|full\s*song|full\s*video|full\s*audio|'
    r'video\s*song|audio\s*song|audio|video|visualizer|motion\s*poster|'
    r'4k|uhd|hd|hq|remaster(?:ed)?|soundtrack|ost|from|feat\.?|ft\.?|featuring|'
    r'teaser|promo|trailer|hd\s*video|4k\s*video)\b',
    caseSensitive: false,
  );
  static final RegExp _lofiPattern = RegExp(
    r'\blo[\s\-]+fi\b',
    caseSensitive: false,
  );
  static final RegExp _officialLabelPattern = RegExp(
    r'(?:vevo\b|[-–—]\s*topic\s*$|\btopic\s*$|'
    r'\b(?:t[\s\-]?series|sony\s*music|think\s*music|saregama|zee\s*music|'
    r'aditya\s*music|sun\s*tv|yrf|yash\s*raj|universal\s*music|'
    r'warner\s*music|atlantic\s*records?|republic\s*records?|interscope|'
    r'columbia\s*records?|rca\s*records?|def\s*jam|virgin\s*records?|'
    r'capitol\s*records?|lahari\s*music|junglee\s*music|eros\s*now|divo|'
    r'speed\s*records|white\s*hill|svf|ishtar|geet\s*mp3|'
    r'tips\s*(?:official|music|industries)?|anand\s*audio|muzik\s*247|'
    r'satyam\s*audios?|manorama\s*music|times\s*music|shemaroo|hombale|'
    r'vyrl|coke\s*studio|ultra\s*music|monstercat|spinnin|nocopyrightsounds|ncs)\b)',
    caseSensitive: false,
  );

  static final RegExp _leadingPrefixSegment = RegExp(
    r'^(?:coke\s*studio(?:\s+(?:pakistan|india|bharat|bangla|season\s*\d+))?|'
    r'season\s*\d+|s\d{1,2}|episode\s*\d+|ep\.?\s*\d+|mtv\s*unplugged|'
    r'colors\s*show|tiny\s*desk)$',
    caseSensitive: false,
  );

  static const Set<String> _versions = <String>{
    'cover',
    'remix',
    'slowed',
    'reverb',
    'karaoke',
    '8d',
    '16d',
    'lofi',
    'instrumental',
    'ringtone',
    'status',
    'shorts',
    'mashup',
    'live',
    'sped',
    'nightcore',
    'unplugged',
    'acoustic',
    'reprise',
    'bootleg',
    'tribute',
    'extended',
    'piano',
    'guitar',
    'flute',
    'violin',
  };

  static const Set<String> _preserveBracketTerms = _versions;

  static const Set<String> _segmentNoiseOnly = <String>{
    'official',
    'audio',
    'video',
    'lyrics',
    'lyric',
    'lyrical',
    'full',
    'song',
    'music',
    'hd',
    '4k',
    'uhd',
    'hq',
  };

  static const Set<String> _artistNoiseWords = <String>{
    'music',
    'official',
    'topic',
    'records',
    'record',
    'channel',
    'entertainment',
    'studios',
    'studio',
    'productions',
    'production',
    'vevo',
    'various',
    'artists',
    'artist',
    'the',
    'and',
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
    'with',
    'from',
    'song',
    'feat',
    'ft',
  };

  static String _stripTitleNoise(String value) {
    String cleaned = value.trim();
    if (cleaned.isEmpty) return '';
    cleaned = cleaned.replaceAll(_fromQuoteClause, ' ');
    cleaned = cleaned.replaceAllMapped(_bracketedSegment, (Match m) {
      final String inner = (m.group(1) ?? m.group(2) ?? '').trim();
      if (inner.isEmpty) return ' ';
      final Set<String> innerWords = _guardWords(inner);
      if (innerWords.any(_preserveBracketTerms.contains)) {
        return ' $inner ';
      }
      if (_bracketNoiseKeywords.hasMatch(inner)) {
        return ' ';
      }
      return ' $inner ';
    });
    cleaned = cleaned
        .replaceAll(_trailingFeatClause, ' ')
        .replaceAll(_multiWordNoisePattern, ' ')
        .replaceAll(_standaloneNoisePattern, ' ');
    return cleaned;
  }

  static Set<String> _guardWords(String value) {
    final String normalized = value.toLowerCase().replaceAll(
      _lofiPattern,
      ' lofi ',
    );
    return _words.allMatches(normalized).map((Match m) => m.group(0)!).toSet();
  }

  static List<String> _tokenize(String value) => _words
      .allMatches(value.toLowerCase())
      .map((Match m) => m.group(0)!)
      .toList(growable: false);

  /// Normalizes case and punctuation while stripping common noise tags like
  /// `(Official Video)`, `(Lyrical)`, `(Full Song)`, `(Audio)`, `[4K]`, `[HD]`,
  /// `From "..."`, and `feat.`/`ft.`.
  static String normalizeTitle(String value) {
    final String stripped = _stripTitleNoise(value);
    final List<String> tokens = _tokenize(stripped);
    if (tokens.isNotEmpty) {
      return tokens.join(' ');
    }
    return _tokenize(value).join(' ');
  }

  /// Extracts the primary song title segment across pipe/dash separators
  /// (`"Song | Movie | Artist"` -> `"song"`), skipping leading show/season
  /// prefixes (`"Coke Studio | Season 14 | Pasoori | Ali Sethi"` -> `"pasoori"`).
  static String primaryTitle(String value) {
    final List<String> segments = titleSegments(value);
    if (segments.isNotEmpty) {
      for (int i = 0; i < segments.length; i++) {
        final String seg = segments[i];
        if (i < segments.length - 1 &&
            (_leadingPrefixSegment.hasMatch(seg) ||
                isOfficialOrLabelChannel(seg))) {
          continue;
        }
        return seg;
      }
      return segments.first;
    }
    return normalizeTitle(value);
  }

  /// Splits [value] on pipe/dash separators and returns normalized non-noise
  /// title segments.
  static List<String> titleSegments(String value) {
    final List<String> out = <String>[];
    for (final String rawSeg in value.split(_segmentSeparator)) {
      final String stripped = _stripTitleNoise(rawSeg);
      final List<String> tokens = _tokenize(stripped);
      if (tokens.isEmpty) continue;
      if (tokens.every(_segmentNoiseOnly.contains)) continue;
      out.add(tokens.join(' '));
    }
    return out;
  }

  /// Returns the first credited artist, ignoring a channel's Topic suffix.
  static String primaryArtist(String? value) => normalizeTitle(
    (value ?? '').replaceFirst(_topicSuffix, '').split(_artistSeparator).first,
  );

  /// Extracts all normalized credited artist entries from [value].
  static List<String> artistCredits(String? value) {
    final String clean = (value ?? '').replaceFirst(_topicSuffix, '').trim();
    if (clean.isEmpty) return const <String>[];
    final List<String> credits = <String>[];
    final Set<String> seen = <String>{};
    for (final String part in clean.split(_artistSeparator)) {
      final String norm = normalizeTitle(part);
      if (norm.isNotEmpty && seen.add(norm)) {
        credits.add(norm);
      }
    }
    return credits;
  }

  /// Returns `true` when [artistOrChannel] identifies an official label, VEVO,
  /// or `- Topic` auto-generated music channel.
  static bool isOfficialOrLabelChannel(String? artistOrChannel) {
    final String clean = (artistOrChannel ?? '').trim();
    if (clean.isEmpty) return false;
    return _officialLabelPattern.hasMatch(clean);
  }

  /// Evaluates [candidateTitle], [candidateArtist], and [candidateDurationMs]
  /// against the target track using the 2-Tier verification rules.
  static TrackMatchEvaluation? evaluate({
    required String title,
    required String? artist,
    required int? durationMs,
    required String candidateTitle,
    required String? candidateArtist,
    required int? candidateDurationMs,
    String? album,
    String? candidateAlbum,
    int tier1ToleranceMs = tier1DurationToleranceMs,
    int tier2ToleranceMs = tier2DurationToleranceMs,
  }) {
    final String origWhole = normalizeTitle(title);
    final List<String> origSegments = titleSegments(title);
    final String origPrimary = origSegments.isNotEmpty
        ? origSegments.first
        : origWhole;
    final String candWhole = normalizeTitle(candidateTitle);
    final List<String> candSegments = titleSegments(candidateTitle);
    if (origPrimary.isEmpty || candWhole.isEmpty) {
      return null;
    }

    // Strict Variant Guard across ALL tiers.
    final Set<String> origGuardWords = _guardWords(title);
    final Set<String> candTitleGuardWords = _guardWords(candidateTitle);
    final Set<String> origArtistGuardWords = _guardWords(artist ?? '');
    final Set<String> candArtistGuardWords = _guardWords(candidateArtist ?? '');
    for (final String word in _versions) {
      if (origGuardWords.contains(word) != candTitleGuardWords.contains(word)) {
        return null;
      }
      if (candArtistGuardWords.contains(word) &&
          !origGuardWords.contains(word) &&
          !origArtistGuardWords.contains(word)) {
        return null;
      }
    }

    final bool bothDurationsKnown =
        durationMs != null &&
        durationMs > 0 &&
        candidateDurationMs != null &&
        candidateDurationMs > 0;
    final int? gap = bothDurationsKnown
        ? (durationMs - candidateDurationMs).abs()
        : null;
    if (gap != null && gap > tier2ToleranceMs) {
      return null;
    }

    final List<String> origCredits = artistCredits(artist);
    final String candArtistNorm = normalizeTitle(
      (candidateArtist ?? '').replaceFirst(_topicSuffix, ''),
    );
    final List<String> candArtistCredits = artistCredits(candidateArtist);
    final String origAlbumNorm = normalizeTitle(album ?? '');
    final String candAlbumNorm = normalizeTitle(candidateAlbum ?? '');
    final bool isOfficialChannel = isOfficialOrLabelChannel(candidateArtist);

    final Set<String> knownContextTokens = <String>{
      for (final String c in origCredits) ..._tokenize(c),
      for (final String c in candArtistCredits) ..._tokenize(c),
      ..._tokenize(origAlbumNorm),
      ..._tokenize(candAlbumNorm),
    };

    final bool artistInArtistField = _matchesCreditList(
      origCredits,
      candArtistNorm,
      candArtistCredits,
    );
    final bool artistInTitle = _matchesArtistInTitle(
      origCredits,
      candWhole,
      candSegments,
      isOfficialChannel: isOfficialChannel,
    );
    final bool strongArtistMatch = artistInArtistField || artistInTitle;

    final bool strongTitleMatch = _isStrongTitleMatch(
      origPrimary: origPrimary,
      origWhole: origWhole,
      candWhole: candWhole,
      candSegments: candSegments,
      knownContextTokens: knownContextTokens,
    );

    if (strongTitleMatch &&
        strongArtistMatch &&
        (gap == null || gap <= tier1ToleranceMs)) {
      final int score =
          30000 -
          (gap ?? 1500) +
          (artistInArtistField ? 300 : 0) +
          (candWhole == origPrimary ? 200 : 0);
      return (
        tier: TrackMatchTier.tier1HighConfidence,
        score: score,
        durationDiffMs: gap,
      );
    }

    final bool broadTitleMatch = _isBroadTitleMatch(
      origPrimary: origPrimary,
      candWhole: candWhole,
      candSegments: candSegments,
      knownContextTokens: knownContextTokens,
    );
    if (!broadTitleMatch) {
      return null;
    }

    final bool broadArtistMatch =
        strongArtistMatch ||
        _matchesArtistTokensBroadly(
          origCredits,
          candWhole: candWhole,
          candArtistNorm: candArtistNorm,
          candAlbumNorm: candAlbumNorm,
        );

    final bool hasRequestedArtist = origCredits.isNotEmpty;
    final bool albumVerified =
        origAlbumNorm.isNotEmpty &&
        origAlbumNorm != origPrimary &&
        _containsAllTokens(
          <String>{..._tokenize(candWhole), ..._tokenize(candAlbumNorm)},
          _tokenize(origAlbumNorm),
        );
    final bool tier2Authorized = hasRequestedArtist
        ? (broadArtistMatch || (isOfficialChannel && albumVerified))
        : (isOfficialChannel || albumVerified);
    if (!tier2Authorized) {
      return null;
    }

    final int score =
        10000 -
        ((gap ?? 3000) ~/ 10) +
        (broadArtistMatch ? 400 : 0) +
        (isOfficialChannel ? 250 : 0) +
        (strongTitleMatch ? 200 : 0);
    return (
      tier: TrackMatchTier.tier2BroadFallback,
      score: score,
      durationDiffMs: gap,
    );
  }

  /// Convenience wrapper returning the numeric confidence score from [evaluate].
  /// When [allowTier2] is `false`, returns only Tier 1 scores.
  static int? score({
    required String title,
    required String? artist,
    required int? durationMs,
    required String candidateTitle,
    required String? candidateArtist,
    required int? candidateDurationMs,
    String? album,
    String? candidateAlbum,
    bool allowTier2 = true,
  }) {
    final TrackMatchEvaluation? result = evaluate(
      title: title,
      artist: artist,
      durationMs: durationMs,
      candidateTitle: candidateTitle,
      candidateArtist: candidateArtist,
      candidateDurationMs: candidateDurationMs,
      album: album,
      candidateAlbum: candidateAlbum,
    );
    if (result == null) return null;
    if (!allowTier2 && result.tier != TrackMatchTier.tier1HighConfidence) {
      return null;
    }
    return result.score;
  }

  static bool _matchesCreditList(
    List<String> origCredits,
    String candArtistNorm,
    List<String> candArtistCredits,
  ) {
    if (origCredits.isEmpty || candArtistNorm.isEmpty) return false;
    final String candCompact = candArtistNorm.replaceAll(' ', '');
    for (final String orig in origCredits) {
      final String origCompact = orig.replaceAll(' ', '');
      if (candArtistNorm == orig ||
          candArtistCredits.contains(orig) ||
          (origCompact.length >= 4 && candCompact == origCompact)) {
        return true;
      }
      if (_containsPhrase(candArtistNorm, orig) ||
          (candArtistNorm.length >= 4 &&
              _containsPhrase(orig, candArtistNorm))) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesArtistInTitle(
    List<String> origCredits,
    String candWhole,
    List<String> candSegments, {
    required bool isOfficialChannel,
  }) {
    if (origCredits.isEmpty || candWhole.isEmpty) return false;
    for (final String orig in origCredits) {
      if (candSegments.contains(orig) || _containsPhrase(candWhole, orig)) {
        return true;
      }
      final List<String> tokens = _tokenize(orig)
          .where((String t) => t.length >= 5 && !_artistNoiseWords.contains(t))
          .toList(growable: false);
      if (tokens.isNotEmpty &&
          (isOfficialChannel || _tokenize(orig).length >= 2)) {
        final Set<String> titleTokens = _tokenize(candWhole).toSet();
        if (tokens.any(titleTokens.contains)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _matchesArtistTokensBroadly(
    List<String> origCredits, {
    required String candWhole,
    required String candArtistNorm,
    required String candAlbumNorm,
  }) {
    if (origCredits.isEmpty) return false;
    final Set<String> haystackTokens = <String>{
      ..._tokenize(candWhole),
      ..._tokenize(candArtistNorm),
      ..._tokenize(candAlbumNorm),
    };
    for (final String orig in origCredits) {
      final List<String> tokens = _tokenize(
        orig,
      ).where((String t) => !_artistNoiseWords.contains(t)).toList();
      if (tokens.isEmpty) continue;
      final bool hasSignificantToken = tokens.any(
        (String t) =>
            (t.length >= 4 && haystackTokens.contains(t)) ||
            (tokens.length == 1 &&
                t.length >= 2 &&
                haystackTokens.contains(t)),
      );
      if (hasSignificantToken) {
        return true;
      }
    }
    return false;
  }

  static bool _isStrongTitleMatch({
    required String origPrimary,
    required String origWhole,
    required String candWhole,
    required List<String> candSegments,
    required Set<String> knownContextTokens,
  }) {
    if (candWhole == origPrimary || candWhole == origWhole) {
      return true;
    }
    if (candSegments.any((String s) => s == origPrimary || s == origWhole)) {
      return true;
    }
    final List<String> origTokens = _tokenize(origPrimary);
    final List<String> candTokens = _tokenize(candWhole);
    if (_startsWithTokens(candTokens, origTokens)) {
      final List<String> rest = candTokens.skip(origTokens.length).toList();
      if (rest.isNotEmpty && rest.every(knownContextTokens.contains)) {
        return true;
      }
    }
    if (candSegments.isNotEmpty) {
      final List<String> firstSegTokens = _tokenize(candSegments.first);
      if (_startsWithTokens(firstSegTokens, origTokens)) {
        final List<String> rest = firstSegTokens
            .skip(origTokens.length)
            .toList();
        if (rest.every(knownContextTokens.contains)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _isBroadTitleMatch({
    required String origPrimary,
    required String candWhole,
    required List<String> candSegments,
    required Set<String> knownContextTokens,
  }) {
    final List<String> origAllTokens = _tokenize(origPrimary);
    final List<String> origCore = origAllTokens
        .where((String t) => !_stopWords.contains(t))
        .toList(growable: false);
    final List<String> requiredTokens = origCore.isNotEmpty
        ? origCore
        : origAllTokens;
    if (requiredTokens.isEmpty) return false;

    final Set<String> origTokenSet = origAllTokens.toSet();
    final Iterable<String> candidates = <String>[
      ...candSegments,
      candWhole,
    ];
    for (final String seg in candidates) {
      final List<String> segTokens = _tokenize(seg);
      final Set<String> segTokenSet = segTokens.toSet();
      if (!_containsAllTokens(segTokenSet, requiredTokens)) {
        continue;
      }
      final List<String> extra = segTokens
          .where(
            (String t) =>
                !origTokenSet.contains(t) &&
                !_stopWords.contains(t) &&
                !knownContextTokens.contains(t),
          )
          .toList(growable: false);
      if (origAllTokens.length == 1) {
        if (extra.isEmpty) {
          return true;
        }
        continue;
      }
      final double precision =
          requiredTokens.length / (requiredTokens.length + extra.length);
      if (extra.length <= 3 && precision >= 0.5) {
        return true;
      }
    }
    return false;
  }

  static bool _containsPhrase(String haystack, String phrase) {
    if (haystack.isEmpty || phrase.isEmpty) return false;
    final List<String> hTokens = _tokenize(haystack);
    final List<String> pTokens = _tokenize(phrase);
    if (pTokens.isEmpty || hTokens.length < pTokens.length) return false;
    for (int i = 0; i <= hTokens.length - pTokens.length; i++) {
      bool match = true;
      for (int j = 0; j < pTokens.length; j++) {
        if (hTokens[i + j] != pTokens[j]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
    return false;
  }

  static bool _startsWithTokens(List<String> full, List<String> prefix) {
    if (prefix.isEmpty || full.length < prefix.length) return false;
    for (int i = 0; i < prefix.length; i++) {
      if (full[i] != prefix[i]) return false;
    }
    return true;
  }

  static bool _containsAllTokens(Set<String> haystack, List<String> needles) {
    for (final String needle in needles) {
      if (!haystack.contains(needle)) return false;
    }
    return true;
  }
}
