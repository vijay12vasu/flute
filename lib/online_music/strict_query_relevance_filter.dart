import 'dart:math' as math;

import 'online_music_models.dart';
import 'search_query_analyzer.dart';
import 'track_language_detector.dart';

/// Hard 3-tier partition guaranteeing official studio originals always appear
/// above secondary versions and derivative remixes/edits/covers unless queried.
enum SearchResultTier { officialStudio, secondaryOfficial, derivativeRemix }

/// Typo-tolerant query relevance filter & hard 3-tier studio ranker matching
/// across track title, artist, and album while dropping unrelated filler results
/// so `"No matching songs found"` triggers honestly on junk queries.
abstract final class StrictQueryRelevanceFilter {
  static final RegExp _parenSuffix = RegExp(
    r'\s*[\(\[][^)\]]*(official|lyric|lyrics|audio|video|from|hd|4k|full|remaster)[^)\]]*[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _featParenSuffix = RegExp(
    r'\s*[\(\[](feat\.?|ft\.?|with)\s+[^)\]]*[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _topicSuffix = RegExp(
    r'\s*-\s*topic$',
    caseSensitive: false,
  );
  static final RegExp _repeatedCharPattern = RegExp(r'(.)\1+');
  static final RegExp _explicitQueryVariantPattern = RegExp(
    r'\b(remix|slowed|reverb|lofi|lo\s*[-]?\s*fi|cover|karaoke|instrumental|8d|16d|sped\s*up|speed\s*up|nightcore|live|unplugged|acoustic|mashup|bgm)\b',
    caseSensitive: false,
  );
  static final RegExp _derivativeTermPattern = RegExp(
    r'\b(remix|slowed|reverb|sped\s*up|speed\s*up|nightcore|8d|16d|lofi|lo\s*[-]?\s*fi|mashup|dj|cover|karaoke|instrumental|ringtone|status|whatsapp|reels|tiktok|shorts|edit|bass\s*boosted|trap|bootleg|tribute|piano\s*version|guitar\s*version|flute\s*version|violin\s*version|ai\s*cover|fan\s*made|version|mix|jukebox|nonstop|1\s*hour|extended|re[\s\-]?upload)\b',
    caseSensitive: false,
  );
  static final RegExp _tier3ArtistChannelPattern = RegExp(
    r'\b(remix|slowed|reverb|lofi|lo\s*[-]?\s*fi|mashup|cover|karaoke|ringtone|status|whatsapp|edits?|lyrics\s*hub|beats|bgm\s*hub|club\s*dj|fan\s*made|bootleg|nightcore|1\s*hour|nonstop|tribute|ai\s*cover)\b',
    caseSensitive: false,
  );
  static final RegExp _djTokenPattern = RegExp(r'\bdj\b', caseSensitive: false);
  static final RegExp _junkTitlePattern = RegExp(
    r'(?:#\s*shorts?\b|\b(?:shorts?|whatsapp\s*status|full\s*screen\s*status|black\s*screen(?:\s*status)?|lyrics?\s*status|status\s*video|ring\s*tone|tiktok|reels?|1\s*hour|nonstop|jukebox|full\s*album|reaction|review|official\s*trailer|movie\s*trailer|official\s*teaser|movie\s*teaser|glimpse|promo\s*video|making\s*of|behind\s*the\s*scenes|interview|podcast|audio\s*launch|press\s*meet|spoof|parody|dialogue)\b)',
    caseSensitive: false,
  );
  static final RegExp _tier2TitlePattern = RegExp(
    r'\b(ost|bgm|theme|score|soundtrack|intro|acoustic|unplugged|reprise|live|concert|lyrical|lyric\s*video|lyrics\s*video)\b',
    caseSensitive: false,
  );
  static final RegExp _tier2AlbumPattern = RegExp(
    r'\b(acoustic|unplugged|reprise|live|concert)\b',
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
  static final RegExp _ostBgmPattern = RegExp(
    r'\b(ost|bgm|theme|score|soundtrack|intro)\b',
    caseSensitive: false,
  );

  static const int _maxTier3Results = 8;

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

  static const Set<String> _artistSearchFillers = <String>{
    'hits',
    'hit',
    'best',
    'top',
    'all',
    'collection',
    'favorites',
    'favourites',
    'track',
    'tracks',
    'playlist',
    'mixes',
    'album',
    'albums',
  };

  static const Set<String> _albumSearchFillers = <String>{
    'album',
    'albums',
    'movie',
    'movies',
    'film',
    'films',
    'soundtrack',
    'tracklist',
  };

  /// Whether [track] is a non-music upload (Shorts, WhatsApp/screen status,
  /// ringtone, trailer, teaser, reaction, interview, 1-hour loop, jukebox)
  /// that should be dropped unless [query] explicitly searches for those terms.
  static bool isJunkNonSongUpload(String query, OnlineTrackResult track) {
    if (_junkTitlePattern.hasMatch(query)) {
      return false;
    }
    if (_junkTitlePattern.hasMatch(track.title)) {
      return true;
    }
    if (track.providerId == OnlineSourceProviders.youtube ||
        track.providerId == OnlineSourceProviders.newpipe) {
      final String artist = track.artist?.trim() ?? '';
      if (artist.isNotEmpty && _junkTitlePattern.hasMatch(artist)) {
        return true;
      }
      if (track.encryptedMediaUrl.toLowerCase().contains('/shorts/')) {
        return true;
      }
      final int? dur = track.durationMs;
      if (dur != null &&
          dur > 0 &&
          !queryRequestsVariant(query) &&
          (dur < 45000 || dur > 720000)) {
        return true;
      }
    }
    return false;
  }

  /// Rich normalized alphanumeric space-collapsed form (diacritics stripped,
  /// dotted initials joined, glued artist compounds split).
  static String normalize(String input) {
    return SearchQueryAnalyzer.normalizeRich(input);
  }

  /// Collapses consecutive repeated letters (`feell` -> `feel`, `arijiit` -> `arijit`).
  static String collapseRepeatedChars(String input) {
    return input.replaceAllMapped(
      _repeatedCharPattern,
      (Match m) => m.group(1)!,
    );
  }

  /// Computes Damerau-Levenshtein edit distance (insertions, deletions,
  /// substitutions, and adjacent transpositions).
  static int damerauLevenshteinDistance(String source, String target) {
    if (source == target) {
      return 0;
    }
    final int m = source.length;
    final int n = target.length;
    if (m == 0) {
      return n;
    }
    if (n == 0) {
      return m;
    }

    final List<List<int>> dp = List<List<int>>.generate(
      m + 1,
      (_) => List<int>.filled(n + 1, 0),
    );
    for (int i = 0; i <= m; i++) {
      dp[i][0] = i;
    }
    for (int j = 0; j <= n; j++) {
      dp[0][j] = j;
    }

    for (int i = 1; i <= m; i++) {
      for (int j = 1; j <= n; j++) {
        final int cost = source.codeUnitAt(i - 1) == target.codeUnitAt(j - 1)
            ? 0
            : 1;
        int best = dp[i - 1][j] + 1;
        final int ins = dp[i][j - 1] + 1;
        if (ins < best) best = ins;
        final int sub = dp[i - 1][j - 1] + cost;
        if (sub < best) best = sub;
        if (i > 1 &&
            j > 1 &&
            source.codeUnitAt(i - 1) == target.codeUnitAt(j - 2) &&
            source.codeUnitAt(i - 2) == target.codeUnitAt(j - 1)) {
          final int trans = dp[i - 2][j - 2] + 1;
          if (trans < best) best = trans;
        }
        dp[i][j] = best;
      }
    }
    return dp[m][n];
  }

  /// Fast Damerau-Levenshtein <= 1 check (single substitution, insertion,
  /// deletion, or adjacent transposition) for tokens of length >= 4.
  static bool isWithinOneEdit(String queryToken, String candidateToken) {
    if (queryToken == candidateToken) {
      return true;
    }
    if (queryToken.length < 4 || candidateToken.length < 4) {
      return false;
    }
    if ((queryToken.length - candidateToken.length).abs() > 1) {
      return false;
    }
    return damerauLevenshteinDistance(queryToken, candidateToken) <= 1;
  }

  /// Checks fuzzy token similarity supporting 1 edit on 4-6 char tokens and
  /// 2 edits on 7+ char tokens (either query or candidate token >= 7 chars
  /// when both have >= 5 chars).
  static bool isWithinFuzzyEdits(
    String queryToken,
    String candidateToken, {
    bool allowTwoEditsForLongTokens = false,
  }) {
    if (queryToken == candidateToken) {
      return true;
    }
    final int lenA = queryToken.length;
    final int lenB = candidateToken.length;
    if (lenA < 4 || lenB < 4) {
      return false;
    }
    final int maxLen = lenA > lenB ? lenA : lenB;
    final int minLen = lenA < lenB ? lenA : lenB;
    final int maxEdits =
        (allowTwoEditsForLongTokens && maxLen >= 7 && minLen >= 5) ? 2 : 1;
    if ((lenA - lenB).abs() > maxEdits) {
      return false;
    }
    return damerauLevenshteinDistance(queryToken, candidateToken) <= maxEdits;
  }

  static final RegExp _studioNoiseSuffix = RegExp(
    r'(\s*[\(\[][^)\]]*(official\s*(music\s*)?(video|audio)?|4k|hd|uhd|lyrical?|lyrics?|full\s*(video\s*)?song|audio\s*song|visualizer|video\s*song|motion\s*poster|from\s*"[^"]*"|from\s+\x27[^\x27]*\x27)[^)\]]*[\)\]]|\s*[-|]\s*(official\s*(music\s*)?(video|audio)|full\s*(video\s*)?song|lyric(al)?\s*video|audio\s*song).*$)',
    caseSensitive: false,
  );
  static final RegExp _multiSpace = RegExp(r'\s{2,}');

  /// Strips noisy upload/video tags (`(Official Video)`, `[4K Lyrical]`,
  /// `(From "...")`, `Full Video Song`, `Lyric Video`, `Audio Song`) while
  /// preserving meaningful title words and musical edits (`Remix`, `Slowed`,
  /// `Acoustic`) so playlists, Search, and Now Playing look like studio releases.
  static String cleanStudioTitle(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return trimmed;
    }
    String cleaned = trimmed.replaceAll(_studioNoiseSuffix, ' ');
    cleaned = cleaned
        .replaceAll(_multiSpace, ' ')
        .replaceAll(RegExp(r'[\s\-|]+$'), '')
        .trim();
    return cleaned.isEmpty ? trimmed : cleaned;
  }

  /// Applies [cleanStudioTitle] and cleans channel `- Topic` tags cleanly.
  static OnlineTrackResult cleanStudioTrack(OnlineTrackResult track) {
    final String cleanedTitle = cleanStudioTitle(track.title);
    final String? rawArtist = track.artist?.trim();
    final String? cleanedArtist = (rawArtist == null || rawArtist.isEmpty)
        ? track.artist
        : rawArtist.replaceAll(_topicSuffix, '').trim();
    if (cleanedTitle == track.title && cleanedArtist == track.artist) {
      return track;
    }
    return track.copyWith(title: cleanedTitle, artist: cleanedArtist);
  }

  /// Filters and deduplicates [candidates] for a **Taste-Based Radio Queue**
  /// seeded by [seed], strictly excluding duplicate titles, covers, remixes,
  /// slowed/reverb edits, and duplicate cover variants of the searched track.
  static List<OnlineTrackResult> filterTasteRadioCandidates(
    OnlineTrackResult seed,
    List<OnlineTrackResult> candidates,
  ) {
    final String seedCleanTitle = cleanStudioTitle(seed.title);
    final String seedBaseNorm = normalize(
      seedCleanTitle.replaceAll(_derivativeTermPattern, ' '),
    );
    final String seedLang = TrackLanguageDetector.detect(
      explicitLanguage: seed.language,
      title: seedCleanTitle,
      artist: seed.artist,
      album: seed.album,
    );
    final String seedKey = dedupeKey(seed);
    final Set<String> seenKeys = <String>{seedKey};
    final Set<String> seenBaseTitles = <String>{
      if (seedBaseNorm.isNotEmpty) seedBaseNorm,
    };
    final Set<String> seenRemoteIds = <String>{seed.remoteId};

    final List<OnlineTrackResult> radio = <OnlineTrackResult>[];
    for (final OnlineTrackResult raw in candidates) {
      if (seenRemoteIds.contains(raw.remoteId)) {
        continue;
      }
      final OnlineTrackResult track = cleanStudioTrack(raw);
      final String candBaseNorm = normalize(
        track.title.replaceAll(_derivativeTermPattern, ' '),
      );
      if (candBaseNorm.isEmpty) {
        continue;
      }
      if (seedLang.isNotEmpty) {
        final String candLang = TrackLanguageDetector.detect(
          explicitLanguage: track.language,
          title: track.title,
          artist: track.artist,
          album: track.album,
        );
        if (candLang.isNotEmpty && candLang != seedLang) {
          continue;
        }
        if (TrackLanguageDetector.hasConflictingLanguageCue(
          expectedLanguage: seedLang,
          title: track.title,
          artist: track.artist,
          album: track.album,
        )) {
          continue;
        }
      }
      if (seedBaseNorm.isNotEmpty &&
          (candBaseNorm == seedBaseNorm ||
              (seedBaseNorm.length >= 5 &&
                  candBaseNorm.contains(seedBaseNorm) &&
                  containsDerivativeKeyword(raw.title)))) {
        continue;
      }
      final String key = dedupeKey(track);
      if (!seenKeys.add(key)) {
        continue;
      }
      if (!seenBaseTitles.add(candBaseNorm)) {
        continue;
      }
      seenRemoteIds.add(track.remoteId);
      radio.add(track);
    }
    return List<OnlineTrackResult>.unmodifiable(radio);
  }

  /// Extracts meaningful search tokens from [query].
  static List<String> tokenizeQuery(String query) {
    final String normalized = normalize(query);
    if (normalized.isEmpty) {
      return const <String>[];
    }
    final List<String> rawTokens = normalized
        .split(' ')
        .where((String t) => t.isNotEmpty)
        .toList(growable: false);
    final List<String> meaningful = rawTokens
        .where((String t) => !_stopWords.contains(t))
        .toList(growable: false);
    return meaningful.isNotEmpty ? meaningful : rawTokens;
  }

  /// Produces a deduplication key pairing normalized base title and primary
  /// artist (removing noise tags like `(Official Video)` or `- Topic`).
  static String dedupeKey(OnlineTrackResult track) {
    final String cleanTitle = normalize(
      track.title.replaceAll(_parenSuffix, ' '),
    );
    final String rawArtist = (track.artist ?? '')
        .replaceAll(_topicSuffix, '')
        .split(',')
        .first;
    final String cleanArtist = normalize(rawArtist);
    if (cleanArtist.isEmpty) {
      return cleanTitle;
    }
    return '$cleanTitle::$cleanArtist';
  }

  /// Whether [text] contains derivative/unofficial variant keywords such as
  /// `remix`, `slowed`, `reverb`, `cover`, `karaoke`, `status`, or `lofi`.
  static bool containsDerivativeKeyword(String text) =>
      _derivativeTermPattern.hasMatch(text);

  /// Whether [query] explicitly asks for a variant such as `remix`, `slowed`,
  /// `lofi`, `cover`, `karaoke`, `8d`, `live`, `acoustic`, or `bgm`.
  static bool queryRequestsVariant(String query) =>
      _explicitQueryVariantPattern.hasMatch(query);

  /// Whether [track] originates from an official studio catalog or verified
  /// artist/label channel (`JioSaavn`, `Deezer`, `iTunes`, `YT Music`, `- Topic`,
  /// or official record label channel).
  static bool isOfficialStudioSource(OnlineTrackResult track) {
    switch (track.providerId) {
      case OnlineSourceProviders.jiosaavn:
      case OnlineSourceProviders.deezer:
      case OnlineSourceProviders.itunes:
      case OnlineSourceProviders.ytMusic:
      case OnlineSourceProviders.musicBrainz:
        return true;
      case OnlineSourceProviders.youtube:
      case OnlineSourceProviders.newpipe:
        final String artist = track.artist?.trim() ?? '';
        if (artist.isEmpty) {
          return false;
        }
        return _topicSuffix.hasMatch(artist) ||
            _officialLabelPattern.hasMatch(artist);
      default:
        return false;
    }
  }

  /// Classifies [track] against [query] into one of the 3 hard ranking tiers.
  static SearchResultTier classifyTier(
    String query,
    OnlineTrackResult track, {
    int consensusCount = 1,
  }) {
    final bool queryWantsVariant = queryRequestsVariant(query);
    if (queryWantsVariant) {
      final List<String> requestedVariants = _explicitQueryVariantPattern
          .allMatches(query.toLowerCase())
          .map((Match m) => normalize(m.group(0)!))
          .where((String s) => s.isNotEmpty)
          .toList(growable: false);
      final String combined = normalize(
        '${track.title} ${track.album ?? ''} ${track.artist ?? ''}',
      );
      final bool matchesRequested = requestedVariants.any(
        (String v) => combined.contains(v),
      );
      if (matchesRequested) {
        return SearchResultTier.officialStudio;
      }
      if (_isTier3Derivative(track, consensusCount: consensusCount)) {
        return SearchResultTier.derivativeRemix;
      }
      return SearchResultTier.secondaryOfficial;
    }

    if (_isTier3Derivative(track, consensusCount: consensusCount)) {
      return SearchResultTier.derivativeRemix;
    }
    if (_isTier2Secondary(track, consensusCount: consensusCount)) {
      return SearchResultTier.secondaryOfficial;
    }
    return SearchResultTier.officialStudio;
  }

  static bool _isTier3Derivative(
    OnlineTrackResult track, {
    int consensusCount = 1,
  }) {
    final String titleAndAlbum = '${track.title} ${track.album ?? ''}';
    if (_derivativeTermPattern.hasMatch(titleAndAlbum)) {
      return true;
    }
    final String artist = (track.artist ?? '')
        .replaceAll(_topicSuffix, '')
        .trim();
    if (artist.isEmpty) {
      return false;
    }
    if (_tier3ArtistChannelPattern.hasMatch(artist)) {
      return true;
    }
    if (_djTokenPattern.hasMatch(artist) && consensusCount < 2) {
      return true;
    }
    return false;
  }

  static bool _isTier2Secondary(
    OnlineTrackResult track, {
    int consensusCount = 1,
  }) {
    if (_tier2TitlePattern.hasMatch(track.title)) {
      return true;
    }
    final String album = track.album?.trim() ?? '';
    if (album.isNotEmpty && _tier2AlbumPattern.hasMatch(album)) {
      return true;
    }
    final String artist = track.artist?.trim() ?? '';
    if (artist.isNotEmpty && _tier2AlbumPattern.hasMatch(artist)) {
      return true;
    }
    if (!isOfficialStudioSource(track) && consensusCount < 2) {
      return true;
    }
    return false;
  }

  /// Scores [track] against [query], returning `0` when the result is unrelated.
  ///
  /// When [query] does not request a variant, original studio tracks from
  /// official artists rank strictly ahead of secondary and derivative versions.
  static int scoreTrack(
    String query,
    OnlineTrackResult track, {
    SearchPersonalProfile? personalProfile,
    String? learnedTrackKey,
  }) {
    if (isJunkNonSongUpload(query, track)) {
      return 0;
    }
    final AnalyzedSearchQuery analyzed = SearchQueryAnalyzer.analyze(query);
    final List<String> rawTokens = analyzed.meaningfulTokens.isNotEmpty
        ? analyzed.meaningfulTokens
        : tokenizeQuery(query);
    if (rawTokens.isEmpty) {
      return 0;
    }

    final String normTitle = normalize(track.title);
    final String normArtist = normalize(
      (track.artist ?? '').replaceAll(_topicSuffix, ''),
    );
    final String normAlbum = normalize(track.album ?? '');

    final Set<String> titleWords = _wordSet(normTitle);
    final Set<String> artistWords = _wordSet(normArtist);
    final Set<String> albumWords = _wordSet(normAlbum);
    final Set<String> phoneticTitleWords = _wordSet(
      SearchQueryAnalyzer.phoneticKey(normTitle),
    );
    final Set<String> phoneticArtistWords = _wordSet(
      SearchQueryAnalyzer.phoneticKey(normArtist),
    );
    final Set<String> phoneticAlbumWords = _wordSet(
      SearchQueryAnalyzer.phoneticKey(normAlbum),
    );

    if (analyzed.intent == SearchQueryIntent.exploratoryVibe) {
      return _scoreExploratoryVibeTrack(
        query: query,
        analyzed: analyzed,
        track: track,
        tokens: rawTokens,
        normTitle: normTitle,
        normArtist: normArtist,
        normAlbum: normAlbum,
        titleWords: titleWords,
        artistWords: artistWords,
        albumWords: albumWords,
        phoneticTitleWords: phoneticTitleWords,
        phoneticArtistWords: phoneticArtistWords,
        phoneticAlbumWords: phoneticAlbumWords,
        personalProfile: personalProfile,
        learnedTrackKey: learnedTrackKey,
      );
    }

    final List<String> strippedAlbumTokens = rawTokens
        .where((String t) => !_albumSearchFillers.contains(t))
        .toList(growable: false);
    final List<String> tokens = strippedAlbumTokens.isNotEmpty
        ? strippedAlbumTokens
        : rawTokens;
    final String effectiveQuery = tokens.join(' ');

    final String compactAll = collapseRepeatedChars(
      '$normTitle $normArtist $normAlbum'.replaceAll(' ', ''),
    );
    final String phoneticAll = SearchQueryAnalyzer.phoneticKey(
      '$normTitle $normArtist $normAlbum',
    ).replaceAll(' ', '');

    int matchedTokens = 0;
    int score = 0;

    for (final String token in tokens) {
      final int tokenPoints = _scoreToken(
        token: token,
        normTitle: normTitle,
        normArtist: normArtist,
        normAlbum: normAlbum,
        titleWords: titleWords,
        artistWords: artistWords,
        albumWords: albumWords,
        phoneticTitleWords: phoneticTitleWords,
        phoneticArtistWords: phoneticArtistWords,
        phoneticAlbumWords: phoneticAlbumWords,
      );
      if (tokenPoints > 0) {
        matchedTokens += 1;
        score += tokenPoints;
      }
    }

    final int artistPoints = artistMatchScore(effectiveQuery, track);
    final bool matchedByArtist = artistPoints > 0;
    if (matchedByArtist) {
      score += artistPoints;
    }
    final int albumPoints = albumMatchScore(effectiveQuery, track);
    final bool matchedByAlbum = albumPoints > 0;
    if (matchedByAlbum) {
      score += albumPoints;
    }

    final String compactQuery = collapseRepeatedChars(tokens.join());
    final String phoneticQueryCompact = SearchQueryAnalyzer.phoneticKey(
      tokens.join(' '),
    ).replaceAll(' ', '');
    final bool compactHit =
        (compactQuery.length >= 4 && compactAll.contains(compactQuery)) ||
        (phoneticQueryCompact.length >= 4 &&
            phoneticAll.contains(phoneticQueryCompact));

    if (!compactHit && !matchedByArtist && !matchedByAlbum) {
      final int requiredHits = tokens.length <= 2
          ? tokens.length
          : ((tokens.length * 0.6).ceil()).clamp(2, tokens.length);
      if (matchedTokens < requiredHits) {
        return 0;
      }
    } else if (score == 0) {
      score = 18;
    }

    final String collapsedQuery = collapseRepeatedChars(tokens.join(' '));
    final String collapsedTitle = collapseRepeatedChars(normTitle);
    final String collapsedCleanTitle = collapseRepeatedChars(
      normalize(cleanStudioTitle(track.title)),
    );
    if (collapsedTitle == collapsedQuery ||
        collapsedCleanTitle == collapsedQuery) {
      score += 90;
    } else if (collapsedCleanTitle.startsWith(collapsedQuery) ||
        collapsedTitle.startsWith(collapsedQuery)) {
      score += analyzed.intent == SearchQueryIntent.prefixInstant ? 75 : 45;
    } else if (collapsedTitle.contains(collapsedQuery)) {
      score += 24;
    }

    if (analyzed.intent == SearchQueryIntent.prefixInstant) {
      final String collapsedCleanArtist = collapseRepeatedChars(normArtist);
      if (collapsedCleanArtist.startsWith(collapsedQuery)) {
        score += 32;
      }
    }

    if (isOfficialStudioSource(track)) {
      score += 14;
    }
    score += _popularityBoost(track);
    final int? dur = track.durationMs;
    if (dur != null) {
      if (dur >= 105000 && dur <= 450000) {
        // Standard studio song length: 1m 45s – 7m 30s.
        score += 24;
      } else if (dur < 90000) {
        score = score > 20 ? score - 15 : 5;
      }
    }
    if (track.artist?.trim().isNotEmpty ?? false) {
      score += 6;
    }

    final SearchResultTier tier = classifyTier(effectiveQuery, track);
    final bool isOstOrBgm = _ostBgmPattern.hasMatch(track.title);
    if (tier == SearchResultTier.officialStudio) {
      score += 140;
    } else if (tier == SearchResultTier.secondaryOfficial || isOstOrBgm) {
      score += 60;
    } else {
      score = score > 45 ? score - 38 : 5;
    }

    if (personalProfile != null && !personalProfile.isEmpty) {
      score += personalProfile.affinityScore(track);
    }
    if (learnedTrackKey != null &&
        learnedTrackKey.isNotEmpty &&
        tier != SearchResultTier.derivativeRemix) {
      final String candidateKey = SearchQueryAnalyzer.canonicalTrackKey(
        track.title,
        track.artist,
      );
      if (candidateKey == learnedTrackKey) {
        score += 220;
      }
    }

    return score;
  }

  static int _scoreExploratoryVibeTrack({
    required String query,
    required AnalyzedSearchQuery analyzed,
    required OnlineTrackResult track,
    required List<String> tokens,
    required String normTitle,
    required String normArtist,
    required String normAlbum,
    required Set<String> titleWords,
    required Set<String> artistWords,
    required Set<String> albumWords,
    required Set<String> phoneticTitleWords,
    required Set<String> phoneticArtistWords,
    required Set<String> phoneticAlbumWords,
    SearchPersonalProfile? personalProfile,
    String? learnedTrackKey,
  }) {
    final SearchResultTier tier = classifyTier(query, track);
    final bool official = isOfficialStudioSource(track);
    int score = official
        ? 45
        : (tier != SearchResultTier.derivativeRemix ? 28 : 10);

    for (final String token in tokens) {
      score += _scoreToken(
        token: token,
        normTitle: normTitle,
        normArtist: normArtist,
        normAlbum: normAlbum,
        titleWords: titleWords,
        artistWords: artistWords,
        albumWords: albumWords,
        phoneticTitleWords: phoneticTitleWords,
        phoneticArtistWords: phoneticArtistWords,
        phoneticAlbumWords: phoneticAlbumWords,
      );
    }

    if (analyzed.detectedLanguage != null) {
      final String candLang = TrackLanguageDetector.detect(
        explicitLanguage: track.language,
        title: track.title,
        artist: track.artist,
        album: track.album,
      );
      if (candLang == analyzed.detectedLanguage) {
        score += 65;
      } else if (candLang.isNotEmpty ||
          TrackLanguageDetector.hasConflictingLanguageCue(
            expectedLanguage: analyzed.detectedLanguage!,
            title: track.title,
            artist: track.artist,
            album: track.album,
          )) {
        score = score > 55 ? score - 50 : 5;
      }
    }

    score += _popularityBoost(track);
    final int? dur = track.durationMs;
    if (dur != null && dur >= 105000 && dur <= 450000) {
      score += 24;
    }
    if (tier == SearchResultTier.officialStudio) {
      score += 140;
    } else if (tier == SearchResultTier.secondaryOfficial) {
      score += 60;
    } else {
      score = score > 45 ? score - 38 : 5;
    }

    if (personalProfile != null && !personalProfile.isEmpty) {
      score += personalProfile.affinityScore(track);
    }
    if (learnedTrackKey != null &&
        learnedTrackKey.isNotEmpty &&
        tier != SearchResultTier.derivativeRemix &&
        SearchQueryAnalyzer.canonicalTrackKey(track.title, track.artist) ==
            learnedTrackKey) {
      score += 220;
    }
    return score;
  }

  /// Resolves the strongest previously clicked & engaged track key matching
  /// [query] (exact normalized query or matching query prefix of >= 3 chars).
  static String? matchLearnedTrackKey(
    String query,
    Map<String, String> learnedMap,
  ) {
    if (learnedMap.isEmpty) {
      return null;
    }
    final String norm = SearchQueryAnalyzer.normalizeRich(query);
    if (norm.length < 2) {
      return null;
    }
    final String? exact = learnedMap[norm];
    if (exact != null && exact.isNotEmpty) {
      return exact;
    }
    if (norm.length < 3) {
      return null;
    }
    String? bestKey;
    int bestLen = 0;
    for (final MapEntry<String, String> entry in learnedMap.entries) {
      if (entry.value.isEmpty) {
        continue;
      }
      final String k = entry.key;
      if (k.startsWith(norm) || (k.length >= 3 && norm.startsWith(k))) {
        final int overlapLen = k.startsWith(norm) ? norm.length : k.length;
        if (overlapLen > bestLen) {
          bestLen = overlapLen;
          bestKey = entry.value;
        }
      }
    }
    return bestKey;
  }

  /// Filters, deduplicates, merges cross-catalog studio originals, and enforces
  /// strict 3-tier ordering for [tracks] matching [query].
  static List<OnlineTrackResult> filterMergeAndRank(
    String query,
    Iterable<OnlineTrackResult> tracks, {
    SearchPersonalProfile? personalProfile,
    String? learnedTrackKey,
  }) {
    final bool queryWantsVariant = queryRequestsVariant(query);
    final List<_MergedTrackGroup> groups = <_MergedTrackGroup>[];

    for (final OnlineTrackResult track in tracks) {
      final int score = scoreTrack(
        query,
        track,
        personalProfile: personalProfile,
        learnedTrackKey: learnedTrackKey,
      );
      if (score <= 0) {
        continue;
      }

      final String normTitle = _canonicalTitle(track.title);
      final Set<String> artistTokens = _artistTokenSetFromTrack(track);
      final String tierBucket = _dedupeTierBucket(track);

      final _MergedTrackGroup? existing = _findMatchingGroup(
        groups: groups,
        normTitle: normTitle,
        artistTokens: artistTokens,
        tierBucket: tierBucket,
      );

      if (existing == null) {
        final Set<String> consensusCatalogs = <String>{
          if (isOfficialStudioSource(track)) _catalogFamily(track.providerId),
        };
        groups.add(
          _MergedTrackGroup(
            track: track,
            baseScore: score,
            normTitle: normTitle,
            artistTokens: artistTokens,
            tierBucket: tierBucket,
            consensusCatalogs: consensusCatalogs,
          ),
        );
      } else {
        if (isOfficialStudioSource(track)) {
          existing.consensusCatalogs.add(_catalogFamily(track.providerId));
        }
        existing.artistTokens.addAll(artistTokens);
        if (_shouldReplaceMerged(
          existing.track,
          existing.baseScore,
          track,
          score,
        )) {
          existing.track = _mergeMetadata(
            preferred: track,
            secondary: existing.track,
          );
        } else {
          existing.track = _mergeMetadata(
            preferred: existing.track,
            secondary: track,
          );
        }
        if (score > existing.baseScore) {
          existing.baseScore = score;
        }
      }
    }

    final List<
      ({
        OnlineTrackResult track,
        SearchResultTier tier,
        int finalScore,
        String dedupeVariantKey,
      })
    >
    evaluated =
        groups
            .map((_MergedTrackGroup group) {
              final int consensusCount = group.consensusCatalogs.length;
              final SearchResultTier tier = classifyTier(
                query,
                group.track,
                consensusCount: consensusCount,
              );
              final bool isLowPlayJio =
                  group.track.providerId == OnlineSourceProviders.jiosaavn &&
                  group.track.popularityRank != null &&
                  group.track.popularityRank! < 200000;
              final int consensusWeight = isLowPlayJio ? 30 : 140;
              final int consensusBoost = consensusCount >= 2
                  ? consensusWeight * (consensusCount - 1)
                  : 0;
              final String variantSig =
                  '${group.normTitle}::${group.tierBucket}';
              return (
                track: group.track,
                tier: tier,
                finalScore: group.baseScore + consensusBoost,
                dedupeVariantKey: variantSig,
              );
            })
            .toList(growable: false)
          ..sort((a, b) {
            // Hard 3-tier guarantee: Tier 1 < Tier 2 < Tier 3 regardless of text score.
            final int byTier = a.tier.index.compareTo(b.tier.index);
            if (byTier != 0) {
              return byTier;
            }
            final int byScore = b.finalScore.compareTo(a.finalScore);
            if (byScore != 0) {
              return byScore;
            }
            return _providerPriority(a.track.providerId)
                .compareTo(_providerPriority(b.track.providerId));
          });

    if (queryWantsVariant) {
      return List<OnlineTrackResult>.unmodifiable(
        evaluated.map((e) => e.track),
      );
    }

    // Collapse redundant Tier 3 uploads sharing the same base title + variant
    // tag and cap total Tier 3 spam so the bottom list stays tidy.
    final List<OnlineTrackResult> ordered = <OnlineTrackResult>[];
    final Set<String> seenTier3Signatures = <String>{};
    int tier3Count = 0;
    for (final entry in evaluated) {
      if (entry.tier == SearchResultTier.derivativeRemix) {
        if (!seenTier3Signatures.add(entry.dedupeVariantKey)) {
          continue;
        }
        if (tier3Count >= _maxTier3Results) {
          continue;
        }
        tier3Count += 1;
      }
      ordered.add(entry.track);
    }
    return List<OnlineTrackResult>.unmodifiable(ordered);
  }

  static _MergedTrackGroup? _findMatchingGroup({
    required List<_MergedTrackGroup> groups,
    required String normTitle,
    required Set<String> artistTokens,
    required String tierBucket,
  }) {
    if (normTitle.isEmpty) {
      return null;
    }
    for (final _MergedTrackGroup g in groups) {
      if (g.tierBucket != tierBucket || g.normTitle != normTitle) {
        continue;
      }
      if (g.artistTokens.isEmpty && artistTokens.isEmpty) {
        return g;
      }
      if (g.artistTokens.isEmpty || artistTokens.isEmpty) {
        continue;
      }
      final bool sharesArtist = g.artistTokens.any(artistTokens.contains);
      if (sharesArtist) {
        return g;
      }
    }
    return null;
  }

  static int _popularityBoost(OnlineTrackResult track) {
    final int? rank = track.popularityRank;
    if (rank == null || rank <= 0) {
      return 0;
    }
    if (track.providerId == OnlineSourceProviders.jiosaavn) {
      if (rank < 10000) {
        // Low-play homonyms (< 10k plays) sit below mainstream hits.
        return -150;
      }
      if (rank < 50000) {
        return -125;
      }
      if (rank < 200000) {
        return -55;
      }
      final double scaled = (math.log(rank / 200000) / math.ln10) * 52.0;
      return scaled.round().clamp(10, 165);
    }
    // Deezer / catalog rank (0..1,000,000).
    final double catalogScaled = (math.log(1 + rank / 10000) / math.ln10) * 48.0;
    return catalogScaled.round().clamp(10, 95);
  }

  static final RegExp _fromOrStudioClause = RegExp(
    r'\s*[\(\[]\s*(?:from|coke\s*studio|ost|soundtrack)\b[^)\]]*[\)\]]',
    caseSensitive: false,
  );
  static final RegExp _pipeShowPrefix = RegExp(
    r'^(?:coke\s*studio(?:\s+(?:pakistan|india|bharat|bangla|season\s*\d+))?|'
    r'season\s*\d+|s\d{1,2}|episode\s*\d+|ep\.?\s*\d+|mtv\s*unplugged|'
    r'colors\s*show|tiny\s*desk)$',
    caseSensitive: false,
  );

  static String _canonicalTitle(String rawTitle) {
    final String base = cleanStudioTitle(rawTitle)
        .replaceAll(_parenSuffix, ' ')
        .replaceAll(_featParenSuffix, ' ')
        .replaceAll(_fromOrStudioClause, ' ');
    final List<String> segments = base
        .split(RegExp(r'\s*\|\s*|\s+[-–—]\s+|\s*//\s*'))
        .map(normalize)
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.length >= 2) {
      for (int i = 0; i < segments.length; i++) {
        final String seg = segments[i];
        if (i < segments.length - 1 &&
            (_pipeShowPrefix.hasMatch(seg) ||
                _officialLabelPattern.hasMatch(seg))) {
          continue;
        }
        return seg;
      }
    }
    return normalize(base);
  }

  static const Set<String> _artistMergeNoiseWords = <String>{
    'music',
    'official',
    'lyrics',
    'lyric',
    'video',
    'audio',
    'records',
    'record',
    'studio',
    'studios',
    'channel',
    'entertainment',
    'production',
    'productions',
    'the',
    'and',
    'pakistan',
    'india',
  };

  static Set<String> _artistTokenSetFromTrack(OnlineTrackResult track) {
    final Set<String> tokens = _artistTokenSet(track.artist);
    final List<String> segments = track.title.split(RegExp(r'\s*\|\s*'));
    if (segments.length >= 2) {
      tokens.addAll(
        normalize(segments.last)
            .split(' ')
            .where(
              (String w) =>
                  w.length >= 3 && !_artistMergeNoiseWords.contains(w),
            ),
      );
    }
    return tokens;
  }

  static Set<String> _artistTokenSet(String? rawArtist) {
    if (rawArtist == null || rawArtist.trim().isEmpty) {
      return <String>{};
    }
    final String cleaned = rawArtist
        .replaceAll(_topicSuffix, '')
        .replaceAll(
          RegExp(r'\b(feat\.?|ft\.?|with)\b', caseSensitive: false),
          ' ',
        );
    return normalize(cleaned)
        .split(' ')
        .where(
          (String w) => w.length >= 2 && !_artistMergeNoiseWords.contains(w),
        )
        .toSet();
  }

  static String _dedupeTierBucket(OnlineTrackResult track) {
    if (_derivativeTermPattern.hasMatch(
      '${track.title} ${track.album ?? ''}',
    )) {
      final Iterable<String> tags = _derivativeTermPattern
          .allMatches('${track.title} ${track.album ?? ''}'.toLowerCase())
          .map((Match m) => normalize(m.group(0)!))
          .where((String t) => t.isNotEmpty);
      final List<String> sorted = tags.toSet().toList()..sort();
      return 't3:${sorted.join(',')}';
    }
    if (_tier2TitlePattern.hasMatch(track.title) ||
        _tier2AlbumPattern.hasMatch(track.album ?? '')) {
      final Iterable<String> tags = _tier2TitlePattern
          .allMatches('${track.title} ${track.album ?? ''}'.toLowerCase())
          .map((Match m) => normalize(m.group(0)!))
          .where((String t) => t.isNotEmpty);
      final List<String> sorted = tags.toSet().toList()..sort();
      return 't2:${sorted.join(',')}';
    }
    return 't1';
  }

  static String _catalogFamily(String providerId) {
    return switch (providerId) {
      OnlineSourceProviders.youtube ||
      OnlineSourceProviders.ytMusic ||
      OnlineSourceProviders.newpipe => 'yt_catalog',
      _ => providerId,
    };
  }

  static bool _shouldReplaceMerged(
    OnlineTrackResult existing,
    int existingScore,
    OnlineTrackResult candidate,
    int candidateScore,
  ) {
    final bool existingOfficial = isOfficialStudioSource(existing);
    final bool candidateOfficial = isOfficialStudioSource(candidate);
    if (existingOfficial != candidateOfficial) {
      return candidateOfficial;
    }
    if (existing.providerId == OnlineSourceProviders.jiosaavn &&
        candidate.providerId != OnlineSourceProviders.jiosaavn) {
      return false;
    }
    if (candidate.providerId == OnlineSourceProviders.jiosaavn &&
        existing.providerId != OnlineSourceProviders.jiosaavn) {
      return true;
    }
    final int prioCmp = _providerPriority(candidate.providerId)
        .compareTo(_providerPriority(existing.providerId));
    if (prioCmp != 0) {
      return prioCmp < 0;
    }
    return candidateScore > existingScore;
  }

  static OnlineTrackResult _mergeMetadata({
    required OnlineTrackResult preferred,
    required OnlineTrackResult secondary,
  }) {
    final String? nextArt = _pickHigherResArtwork(
      preferred.artworkUrl,
      secondary.artworkUrl,
    );
    final String? nextAlbum = (preferred.album?.trim().isNotEmpty ?? false)
        ? preferred.album
        : secondary.album;
    final String? nextArtist = (preferred.artist?.trim().isNotEmpty ?? false)
        ? preferred.artist
        : secondary.artist;
    final int? nextDuration = preferred.durationMs ?? secondary.durationMs;
    final String? nextArtistId = preferred.artistId ?? secondary.artistId;
    final String? nextAlbumId = preferred.albumId ?? secondary.albumId;
    final int? nextRank =
        (preferred.popularityRank ?? 0) >= (secondary.popularityRank ?? 0)
        ? preferred.popularityRank
        : secondary.popularityRank;
    if (nextArt == preferred.artworkUrl &&
        nextAlbum == preferred.album &&
        nextArtist == preferred.artist &&
        nextDuration == preferred.durationMs &&
        nextArtistId == preferred.artistId &&
        nextAlbumId == preferred.albumId &&
        nextRank == preferred.popularityRank) {
      return preferred;
    }
    return preferred.copyWith(
      artworkUrl: nextArt,
      album: nextAlbum,
      artist: nextArtist,
      durationMs: nextDuration,
      artistId: nextArtistId,
      albumId: nextAlbumId,
      popularityRank: nextRank,
    );
  }

  static String? _pickHigherResArtwork(String? first, String? second) {
    final String a = first?.trim() ?? '';
    final String b = second?.trim() ?? '';
    if (a.isEmpty) {
      return b.isEmpty ? null : b;
    }
    if (b.isEmpty) {
      return a;
    }
    return _artworkQualityScore(b) > _artworkQualityScore(a) ? b : a;
  }

  static int _artworkQualityScore(String url) {
    final String lower = url.toLowerCase();
    if (lower.contains('1000x1000') || lower.contains('maxresdefault')) {
      return 100;
    }
    if (lower.contains('600x600') ||
        lower.contains('500x500') ||
        lower.contains('w544-h544') ||
        lower.contains('500x500-000000-80-0-0')) {
      return 90;
    }
    if (lower.contains('sddefault') || lower.contains('250x250')) {
      return 60;
    }
    if (lower.contains('150x150') || lower.contains('hqdefault')) {
      return 45;
    }
    if (lower.contains('50x50') || lower.contains('100x100')) {
      return 20;
    }
    return 70;
  }

  /// Verifies strict **Duration + Artist Audio Lock** (`±toleranceSeconds`, default
  /// 8s) before bridging non-streamable metadata hits to audio streams.
  static bool matchesAudioLock({
    required OnlineTrackResult target,
    required OnlineTrackResult candidate,
    int toleranceSeconds = 8,
  }) {
    final int? targetMs = target.durationMs;
    final int? candMs = candidate.durationMs;
    if (targetMs != null && targetMs > 0 && candMs != null && candMs > 0) {
      final int diffMs = (targetMs - candMs).abs();
      if (diffMs > toleranceSeconds * 1000) {
        return false;
      }
    }
    final List<String> targetArtistTokens = tokenizeQuery(
      (target.artist ?? '').replaceAll(_topicSuffix, ''),
    );
    if (targetArtistTokens.isEmpty) {
      return true;
    }
    final String candJoined = normalize(
      '${candidate.artist ?? ''} ${candidate.title}',
    );
    final Set<String> candWords = _wordSet(candJoined);
    for (final String token in targetArtistTokens) {
      if (token.length < 2) {
        continue;
      }
      if (candWords.contains(token) || candJoined.contains(token)) {
        return true;
      }
    }
    return false;
  }

  /// Returns a positive score when [track]'s artist/composer tokens cleanly
  /// match [query] (exact, collapsed, prefix, or generous fuzzy typo edit),
  /// ensuring artist-matched tracks are never dropped even if the song title
  /// shares zero words with [query].
  static int artistMatchScore(String query, OnlineTrackResult track) {
    final List<String> rawTokens = tokenizeQuery(query);
    if (rawTokens.isEmpty) {
      return 0;
    }
    final String normArtist = normalize(
      (track.artist ?? '').replaceAll(_topicSuffix, ''),
    );
    if (normArtist.isEmpty) {
      return 0;
    }
    final Set<String> artistWords = _wordSet(normArtist);
    if (artistWords.isEmpty) {
      return 0;
    }
    final String collapsedArtist = collapseRepeatedChars(normArtist);
    final Set<String> phoneticArtistWords = _wordSet(
      SearchQueryAnalyzer.phoneticKey(normArtist),
    );

    final List<String> filteredTokens = rawTokens
        .where((String t) => !_artistSearchFillers.contains(t))
        .toList(growable: false);
    final List<String> effectiveTokens = filteredTokens.isNotEmpty
        ? filteredTokens
        : rawTokens;

    int hits = 0;
    int points = 0;
    int longHits = 0;
    for (final String token in effectiveTokens) {
      final int p = _fieldScore(
        token,
        artistWords,
        collapsedArtist,
        exactWeight: 18,
        prefixWeight: 13,
        typoWeight: 10,
        allowTwoEditsForLongTokens: true,
        phoneticToken: SearchQueryAnalyzer.phoneticKey(token),
        phoneticFieldWords: phoneticArtistWords,
        phoneticWeight: 11,
      );
      if (p > 0) {
        hits += 1;
        points += p;
        if (token.length >= 4) {
          longHits += 1;
        }
      }
    }

    final int required = effectiveTokens.length <= 2
        ? effectiveTokens.length
        : ((effectiveTokens.length * 0.65).ceil()).clamp(
            2,
            effectiveTokens.length,
          );
    if (hits >= required) {
      return points + (hits == effectiveTokens.length ? 28 : 12);
    }

    // Handle queries like `"ed sheren"` where artist metadata omits the
    // short 2-char first token (`"ed"`) and only lists `"Sheeran"`, or
    // compact concatenated queries (`"edsheeran"`).
    if (effectiveTokens.length == 2 && longHits == 1) {
      final int minLen = effectiveTokens
          .map((String t) => t.length)
          .reduce((int a, int b) => a < b ? a : b);
      if (minLen <= 2) {
        return points + 8;
      }
    }

    final String compactQuery = collapseRepeatedChars(effectiveTokens.join());
    final String compactArtist = collapseRepeatedChars(
      normArtist.replaceAll(' ', ''),
    );
    if (compactQuery.length >= 5 &&
        compactArtist.isNotEmpty &&
        (compactArtist.contains(compactQuery) ||
            isWithinFuzzyEdits(
              compactQuery,
              compactArtist,
              allowTwoEditsForLongTokens: true,
            ))) {
      return 24;
    }

    return 0;
  }

  /// Whether [track]'s artist/composer matches [query] (exact or fuzzy).
  static bool isArtistMatch(String query, OnlineTrackResult track) =>
      artistMatchScore(query, track) > 0;

  /// Returns a positive score when [track]'s album/movie name matches [query]
  /// (exact, prefix, or fuzzy), ensuring soundtrack songs from a queried movie
  /// stay grouped cleanly under **Songs**.
  static int albumMatchScore(String query, OnlineTrackResult track) {
    final List<String> rawTokens = tokenizeQuery(query);
    if (rawTokens.isEmpty) {
      return 0;
    }
    final List<String> filteredTokens = rawTokens
        .where((String t) => !_albumSearchFillers.contains(t))
        .toList(growable: false);
    final List<String> effectiveTokens = filteredTokens.isNotEmpty
        ? filteredTokens
        : rawTokens;
    final String normAlbum = normalize(track.album ?? '');
    if (normAlbum.isEmpty) {
      return 0;
    }
    final Set<String> albumWords = _wordSet(normAlbum);
    if (albumWords.isEmpty) {
      return 0;
    }
    final String collapsedAlbum = collapseRepeatedChars(normAlbum);
    int hits = 0;
    int points = 0;
    for (final String token in effectiveTokens) {
      final int p = _fieldScore(
        token,
        albumWords,
        collapsedAlbum,
        exactWeight: 14,
        prefixWeight: 10,
        typoWeight: 7,
      );
      if (p > 0) {
        hits += 1;
        points += p;
      }
    }
    final int required = effectiveTokens.length <= 2
        ? effectiveTokens.length
        : ((effectiveTokens.length * 0.65).ceil()).clamp(
            2,
            effectiveTokens.length,
          );
    if (hits >= required) {
      final String joinedQuery = collapseRepeatedChars(
        effectiveTokens.join(' '),
      );
      final int exactBonus = collapsedAlbum == joinedQuery ? 24 : 8;
      return points + exactBonus;
    }
    return 0;
  }

  /// Whether [track]'s album/movie title matches [query].
  static bool isAlbumMatch(String query, OnlineTrackResult track) =>
      albumMatchScore(query, track) > 0;

  /// Whether [tracks] already contains a strong Tier 1 direct title, artist, or
  /// album match for [query] (as opposed to sparse/loose word matches from a
  /// lyric snippet search).
  static bool hasStrongDirectMatch(
    String query,
    List<OnlineTrackResult> tracks,
  ) {
    final List<String> tokens = tokenizeQuery(query)
        .where((String t) => !_albumSearchFillers.contains(t))
        .toList(growable: false);
    if (tokens.isEmpty || tracks.isEmpty) {
      return false;
    }
    final String collapsedQuery = collapseRepeatedChars(tokens.join(' '));
    for (final OnlineTrackResult t in tracks.take(8)) {
      if (classifyTier(query, t) == SearchResultTier.derivativeRemix) {
        continue;
      }
      final String cleanNormTitle = collapseRepeatedChars(
        normalize(cleanStudioTitle(t.title)),
      );
      if (cleanNormTitle == collapsedQuery ||
          (collapsedQuery.length >= 4 &&
              cleanNormTitle.contains(collapsedQuery))) {
        return true;
      }
      if (isArtistMatch(query, t) || isAlbumMatch(query, t)) {
        return true;
      }
    }
    return false;
  }

  /// Detects a canonical correctly-spelled artist name from provider
  /// corrections, autocomplete suggestions, or official-catalog track artists
  /// when [query] appears misspelled, prefix-shortened, or missing full name.
  static String? detectLikelyCanonicalArtist(
    String query,
    Iterable<OnlineTrackResult> candidates, {
    String? correctedQuery,
    List<String> suggestions = const <String>[],
  }) {
    final List<String> queryTokens = tokenizeQuery(query)
        .where((String t) => !_artistSearchFillers.contains(t))
        .toList(growable: false);
    if (queryTokens.isEmpty) {
      return null;
    }
    final String normQuery = normalize(queryTokens.join(' '));
    final bool hasExactTitleMatch = candidates.any((OnlineTrackResult cand) {
      if (_isTier3Derivative(cand)) {
        return false;
      }
      final String cleanCandTitle = normalize(cleanStudioTitle(cand.title));
      return cleanCandTitle == normQuery;
    });

    final Map<String, ({String name, int score})> counts =
        <String, ({String name, int score})>{};
    for (final OnlineTrackResult cand in candidates) {
      final String rawArtist = (cand.artist ?? '')
          .replaceAll(_topicSuffix, '')
          .trim();
      if (rawArtist.isEmpty || _isTier3Derivative(cand)) {
        continue;
      }
      final Iterable<String> artistParts = rawArtist
          .split(
            RegExp(
              r'\s*[,&]\s*|\s+(?:feat\.?|ft\.?|with)\s+',
              caseSensitive: false,
            ),
          )
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty);
      for (final String part in artistParts) {
        final OnlineTrackResult probe = cand.copyWith(artist: part);
        final int match = artistMatchScore(query, probe);
        if (match <= 0) {
          continue;
        }
        final String normPart = normalize(part);
        if (normPart.isEmpty) {
          continue;
        }
        final int officialBonus = isOfficialStudioSource(cand) ? 6 : 1;
        final existing = counts[normPart];
        counts[normPart] = (
          name: existing?.name ?? part,
          score: (existing?.score ?? 0) + match + officialBonus,
        );
      }
    }

    if (counts.isNotEmpty) {
      final List<({String norm, String name, int score})> ranked =
          counts.entries
              .map(
                (e) => (norm: e.key, name: e.value.name, score: e.value.score),
              )
              .toList()
            ..sort((a, b) => b.score.compareTo(a.score));
      final top = ranked.first;
      if (top.norm != normQuery) {
        return top.name;
      }
      return null;
    }

    if (hasExactTitleMatch) {
      return null;
    }

    final String? cleanCorr = correctedQuery?.trim();
    if (cleanCorr != null &&
        cleanCorr.isNotEmpty &&
        normalize(cleanCorr) != normQuery &&
        !containsDerivativeKeyword(cleanCorr) &&
        !_derivativeTermPattern.hasMatch(cleanCorr)) {
      final Set<String> corrWords = _wordSet(normalize(cleanCorr));
      final bool fuzzyFromQuery = queryTokens.any(
        (String t) =>
            _fieldScore(
              t,
              corrWords,
              collapseRepeatedChars(normalize(cleanCorr)),
              exactWeight: 10,
              prefixWeight: 8,
              typoWeight: 6,
              allowTwoEditsForLongTokens: true,
            ) >
            0,
      );
      if (fuzzyFromQuery) {
        return cleanCorr;
      }
    }

    for (final String suggestion in suggestions) {
      final String clean = suggestion.trim();
      final String normSug = normalize(clean);
      if (clean.isEmpty ||
          normSug == normQuery ||
          containsDerivativeKeyword(clean) ||
          _artistSearchFillers.any(
            (String filler) => _wordSet(normSug).contains(filler),
          )) {
        continue;
      }
      final Set<String> sugWords = _wordSet(normSug);
      final int hits = queryTokens
          .where(
            (String t) =>
                _fieldScore(
                  t,
                  sugWords,
                  collapseRepeatedChars(normSug),
                  exactWeight: 10,
                  prefixWeight: 8,
                  typoWeight: 6,
                  allowTwoEditsForLongTokens: true,
                ) >
                0,
          )
          .length;
      final bool improvedSpelling = queryTokens.any(
        (String t) => !sugWords.contains(t),
      );
      if (hits == queryTokens.length && improvedSpelling) {
        return clean;
      }
    }
    return null;
  }

  /// Derives grouped Artist and Album highlights from ranked [tracks],
  /// excluding Tier 3 fan remixes/edits whenever official tracks exist.
  ///
  /// When [query] is provided, artists fuzzy-matching [query] are sorted first.
  static ({
    List<OnlineArtistHighlight> artists,
    List<OnlineAlbumHighlight> albums,
  })
  deriveHighlights(
    List<OnlineTrackResult> tracks, {
    String? query,
    int maxItems = 12,
  }) {
    final List<OnlineTrackResult> officialPool = tracks
        .where((OnlineTrackResult t) => !_isTier3Derivative(t))
        .toList(growable: false);
    final List<OnlineTrackResult> sourceTracks = officialPool.isNotEmpty
        ? officialPool
        : tracks;

    final Map<String, ({String name, String? art, String? id, int count})>
    artistMap = <String, ({String name, String? art, String? id, int count})>{};
    final Map<
      String,
      ({String title, String? artist, String? art, String? id, int count})
    >
    albumMap =
        <
          String,
          ({String title, String? artist, String? art, String? id, int count})
        >{};

    for (final OnlineTrackResult t in sourceTracks) {
      final String rawArtist = (t.artist ?? '')
          .replaceAll(_topicSuffix, '')
          .split(',')
          .first
          .trim();
      if (rawArtist.isNotEmpty) {
        final String key = normalize(rawArtist);
        if (key.isNotEmpty) {
          final existing = artistMap[key];
          artistMap[key] = (
            name: existing?.name ?? rawArtist,
            art: _pickHigherResArtwork(existing?.art, t.artworkUrl),
            id: existing?.id ?? t.artistId,
            count: (existing?.count ?? 0) + 1,
          );
        }
      }

      final String rawAlbum = t.album?.trim() ?? '';
      if (rawAlbum.isNotEmpty) {
        final String key = normalize(rawAlbum);
        if (key.isNotEmpty) {
          final existing = albumMap[key];
          albumMap[key] = (
            title: existing?.title ?? rawAlbum,
            artist: existing?.artist ?? (rawArtist.isEmpty ? null : rawArtist),
            art: _pickHigherResArtwork(existing?.art, t.artworkUrl),
            id: existing?.id ?? t.albumId,
            count: (existing?.count ?? 0) + 1,
          );
        }
      }
    }

    final List<OnlineArtistHighlight> rawArtists = artistMap.values
        .map(
          (e) => OnlineArtistHighlight(
            name: e.name,
            artworkUrl: e.art,
            trackCount: e.count,
            artistId: e.id,
          ),
        )
        .toList();
    if (query != null && query.trim().isNotEmpty && rawArtists.length > 1) {
      rawArtists.sort((OnlineArtistHighlight a, OnlineArtistHighlight b) {
        final int matchA = artistMatchScore(
          query,
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'h-a',
            title: '',
            artist: a.name,
            encryptedMediaUrl: '',
          ),
        );
        final int matchB = artistMatchScore(
          query,
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'h-b',
            title: '',
            artist: b.name,
            encryptedMediaUrl: '',
          ),
        );
        if (matchA != matchB) {
          return matchB.compareTo(matchA);
        }
        return b.trackCount.compareTo(a.trackCount);
      });
    }
    final List<OnlineArtistHighlight> artists = rawArtists
        .take(maxItems)
        .toList(growable: false);
    final List<OnlineAlbumHighlight> rawAlbums = albumMap.values
        .map(
          (e) => OnlineAlbumHighlight(
            title: e.title,
            artist: e.artist,
            artworkUrl: e.art,
            trackCount: e.count,
            albumId: e.id,
          ),
        )
        .toList();
    if (query != null && query.trim().isNotEmpty && rawAlbums.length > 1) {
      rawAlbums.sort((OnlineAlbumHighlight a, OnlineAlbumHighlight b) {
        final int matchA = albumMatchScore(
          query,
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'alb-a',
            title: '',
            album: a.title,
            encryptedMediaUrl: '',
          ),
        );
        final int matchB = albumMatchScore(
          query,
          OnlineTrackResult(
            providerId: OnlineSourceProviders.jiosaavn,
            remoteId: 'alb-b',
            title: '',
            album: b.title,
            encryptedMediaUrl: '',
          ),
        );
        if (matchA != matchB) {
          return matchB.compareTo(matchA);
        }
        return b.trackCount.compareTo(a.trackCount);
      });
    }
    final List<OnlineAlbumHighlight> albums = rawAlbums
        .take(maxItems)
        .toList(growable: false);
    return (
      artists: List<OnlineArtistHighlight>.unmodifiable(artists),
      albums: List<OnlineAlbumHighlight>.unmodifiable(albums),
    );
  }

  /// Partitions [rankedResults] into **Top result** (strictly Tier 1 when
  /// available), primary **Songs**, **Related songs**, and bottom
  /// **`Remixes & other versions`** (Tier 3).
  static ({
    OnlineTrackResult? topResult,
    List<OnlineTrackResult> songs,
    List<OnlineTrackResult> related,
    List<OnlineTrackResult> remixes,
    bool hasTier1TopResult,
  })
  partitionByTier(String query, List<OnlineTrackResult> rankedResults) {
    if (rankedResults.isEmpty) {
      return (
        topResult: null,
        songs: const <OnlineTrackResult>[],
        related: const <OnlineTrackResult>[],
        remixes: const <OnlineTrackResult>[],
        hasTier1TopResult: false,
      );
    }

    final List<OnlineTrackResult> tier1 = <OnlineTrackResult>[];
    final List<OnlineTrackResult> tier2 = <OnlineTrackResult>[];
    final List<OnlineTrackResult> tier3 = <OnlineTrackResult>[];

    for (final OnlineTrackResult item in rankedResults) {
      switch (classifyTier(query, item)) {
        case SearchResultTier.officialStudio:
          tier1.add(item);
        case SearchResultTier.secondaryOfficial:
          tier2.add(item);
        case SearchResultTier.derivativeRemix:
          tier3.add(item);
      }
    }

    final List<OnlineTrackResult> cleanOrdered = <OnlineTrackResult>[
      ...tier1,
      ...tier2,
    ];
    final bool hasTier1Top = tier1.isNotEmpty;
    final OnlineTrackResult topResult = cleanOrdered.isNotEmpty
        ? cleanOrdered.first
        : tier3.first;
    final List<OnlineTrackResult> remainingClean = cleanOrdered.length > 1
        ? cleanOrdered.sublist(1)
        : const <OnlineTrackResult>[];

    final ({List<OnlineTrackResult> primary, List<OnlineTrackResult> related})
    splitClean = remainingClean.length <= 2
        ? (primary: remainingClean, related: const <OnlineTrackResult>[])
        : partitionPrimaryAndRelated(query, remainingClean);

    return (
      topResult: topResult,
      songs: splitClean.primary,
      related: splitClean.related,
      remixes: List<OnlineTrackResult>.unmodifiable(
        cleanOrdered.isEmpty && tier3.isNotEmpty ? tier3.sublist(1) : tier3,
      ),
      hasTier1TopResult: hasTier1Top,
    );
  }

  /// Partitions already-filtered [rankedResults] into strong primary hits and a
  /// secondary `"Related songs"` list (artist/album/partial keyword matches)
  /// while keeping Tier 3 remixes out of primary hits.
  static ({List<OnlineTrackResult> primary, List<OnlineTrackResult> related})
  partitionPrimaryAndRelated(
    String query,
    List<OnlineTrackResult> rankedResults,
  ) {
    if (rankedResults.length <= 2) {
      return (primary: rankedResults, related: const <OnlineTrackResult>[]);
    }

    final List<String> tokens = tokenizeQuery(query);
    if (tokens.isEmpty) {
      return (primary: rankedResults, related: const <OnlineTrackResult>[]);
    }

    final List<OnlineTrackResult> primary = <OnlineTrackResult>[];
    final List<OnlineTrackResult> related = <OnlineTrackResult>[];

    for (final OnlineTrackResult item in rankedResults) {
      final SearchResultTier tier = classifyTier(query, item);
      if (tier == SearchResultTier.derivativeRemix) {
        related.add(item);
        continue;
      }
      final String collapsedTitle = collapseRepeatedChars(
        normalize(item.title),
      );
      final Set<String> titleWords = _wordSet(normalize(item.title));
      bool hasTitleHit = false;
      for (final String token in tokens) {
        if (_fieldScore(
              token,
              titleWords,
              collapsedTitle,
              exactWeight: 1,
              prefixWeight: 1,
              typoWeight: 1,
            ) >
            0) {
          hasTitleHit = true;
          break;
        }
      }
      if ((hasTitleHit ||
              isArtistMatch(query, item) ||
              isAlbumMatch(query, item)) &&
          primary.length < 10) {
        primary.add(item);
      } else {
        related.add(item);
      }
    }

    if (primary.isEmpty) {
      return (primary: rankedResults, related: const <OnlineTrackResult>[]);
    }

    return (
      primary: List<OnlineTrackResult>.unmodifiable(primary),
      related: List<OnlineTrackResult>.unmodifiable(related),
    );
  }

  static int _providerPriority(String providerId) {
    return switch (providerId) {
      OnlineSourceProviders.jiosaavn => 0,
      OnlineSourceProviders.ytMusic => 1,
      OnlineSourceProviders.deezer => 2,
      OnlineSourceProviders.itunes => 3,
      OnlineSourceProviders.audius => 4,
      OnlineSourceProviders.musicBrainz => 5,
      OnlineSourceProviders.youtube => 6,
      _ => 7,
    };
  }

  static Set<String> _wordSet(String normalized) {
    if (normalized.isEmpty) {
      return const <String>{};
    }
    final List<String> parts = normalized
        .split(' ')
        .where((String w) => w.isNotEmpty)
        .toList(growable: false);
    final Set<String> words = parts.toSet();
    // Join consecutive single-letter initials (e.g. "A. R. Rahman" -> "ar").
    for (int i = 0; i < parts.length - 1; i++) {
      if (parts[i].length == 1 && parts[i + 1].length == 1) {
        words.add('${parts[i]}${parts[i + 1]}');
      }
    }
    return words;
  }

  static int _scoreToken({
    required String token,
    required String normTitle,
    required String normArtist,
    required String normAlbum,
    required Set<String> titleWords,
    required Set<String> artistWords,
    required Set<String> albumWords,
    Set<String> phoneticTitleWords = const <String>{},
    Set<String> phoneticArtistWords = const <String>{},
    Set<String> phoneticAlbumWords = const <String>{},
  }) {
    final String phoneticToken = SearchQueryAnalyzer.phoneticKey(token);
    final int titleScore = _fieldScore(
      token,
      titleWords,
      collapseRepeatedChars(normTitle),
      exactWeight: 18,
      prefixWeight: 13,
      typoWeight: 9,
      phoneticToken: phoneticToken,
      phoneticFieldWords: phoneticTitleWords,
      phoneticWeight: 12,
    );
    if (titleScore > 0) {
      return titleScore;
    }

    final int artistScore = _fieldScore(
      token,
      artistWords,
      collapseRepeatedChars(normArtist),
      exactWeight: 13,
      prefixWeight: 9,
      typoWeight: 7,
      allowTwoEditsForLongTokens: true,
      phoneticToken: phoneticToken,
      phoneticFieldWords: phoneticArtistWords,
      phoneticWeight: 8,
    );
    if (artistScore > 0) {
      return artistScore;
    }

    return _fieldScore(
      token,
      albumWords,
      collapseRepeatedChars(normAlbum),
      exactWeight: 10,
      prefixWeight: 7,
      typoWeight: 5,
      phoneticToken: phoneticToken,
      phoneticFieldWords: phoneticAlbumWords,
      phoneticWeight: 6,
    );
  }

  static int _fieldScore(
    String rawToken,
    Set<String> fieldWords,
    String collapsedField, {
    required int exactWeight,
    required int prefixWeight,
    required int typoWeight,
    bool allowTwoEditsForLongTokens = false,
    String? phoneticToken,
    Set<String> phoneticFieldWords = const <String>{},
    int phoneticWeight = 0,
  }) {
    if (fieldWords.isEmpty && collapsedField.isEmpty) {
      return 0;
    }

    final String collapsedQuery = collapseRepeatedChars(rawToken);
    if (fieldWords.contains(rawToken) || fieldWords.contains(collapsedQuery)) {
      return exactWeight;
    }

    for (final String word in fieldWords) {
      final String collapsedWord = collapseRepeatedChars(word);
      if (collapsedWord == collapsedQuery || collapsedWord == rawToken) {
        return exactWeight;
      }
    }

    if (phoneticToken != null &&
        phoneticToken.length >= 3 &&
        phoneticFieldWords.isNotEmpty) {
      if (phoneticFieldWords.contains(phoneticToken)) {
        return phoneticWeight > 0 ? phoneticWeight : typoWeight;
      }
    }

    if (rawToken.length >= 2 || collapsedQuery.length >= 2) {
      for (final String word in fieldWords) {
        final String collapsedWord = collapseRepeatedChars(word);
        if (word.startsWith(rawToken) ||
            collapsedWord.startsWith(collapsedQuery)) {
          return prefixWeight;
        }
      }
      if (phoneticToken != null &&
          phoneticToken.length >= 4 &&
          phoneticFieldWords.any((String p) => p.startsWith(phoneticToken))) {
        return (phoneticWeight > 0 ? phoneticWeight : prefixWeight);
      }
      if (collapsedQuery.length >= 3 &&
          collapsedField.contains(collapsedQuery)) {
        return prefixWeight;
      }
    }

    if (rawToken.length >= 4 || collapsedQuery.length >= 4) {
      for (final String word in fieldWords) {
        final String collapsedWord = collapseRepeatedChars(word);
        if (isWithinFuzzyEdits(
              rawToken,
              word,
              allowTwoEditsForLongTokens: allowTwoEditsForLongTokens,
            ) ||
            isWithinFuzzyEdits(
              collapsedQuery,
              collapsedWord,
              allowTwoEditsForLongTokens: allowTwoEditsForLongTokens,
            )) {
          return typoWeight;
        }
      }
    }

    return 0;
  }
}

class _MergedTrackGroup {
  _MergedTrackGroup({
    required this.track,
    required this.baseScore,
    required this.normTitle,
    required this.artistTokens,
    required this.tierBucket,
    required this.consensusCatalogs,
  });

  OnlineTrackResult track;
  int baseScore;
  final String normTitle;
  final Set<String> artistTokens;
  final String tierBucket;
  final Set<String> consensusCatalogs;
}
