/// Pure-Dart helper for preserving catalog language tags and inferring a track's
/// primary musical language from Unicode script, artist/composer dictionaries,
/// and album/title cues.
abstract final class TrackLanguageDetector {
  static const Map<String, String> _canonicalAliases = <String, String>{
    'ta': 'Tamil',
    'tamil': 'Tamil',
    'kollywood': 'Tamil',
    'hi': 'Hindi',
    'hindi': 'Hindi',
    'bollywood': 'Hindi',
    'te': 'Telugu',
    'telugu': 'Telugu',
    'tollywood': 'Telugu',
    'ml': 'Malayalam',
    'malayalam': 'Malayalam',
    'mollywood': 'Malayalam',
    'kn': 'Kannada',
    'kannada': 'Kannada',
    'sandalwood': 'Kannada',
    'pa': 'Punjabi',
    'punjabi': 'Punjabi',
    'ur': 'Urdu',
    'urdu': 'Urdu',
    'en': 'English',
    'eng': 'English',
    'english': 'English',
  };

  static const Map<String, List<String>> _artistDictionary =
      <String, List<String>>{
        'Tamil': <String>[
          'anirudh',
          'anirudh ravichander',
          'a.r. rahman',
          'ar rahman',
          'yuvan shankar raja',
          'yuvan',
          'harris jayaraj',
          'ilaiyaraaja',
          'ilayaraja',
          'sai abhyankkar',
          'g.v. prakash',
          'gv prakash',
          'santhosh narayanan',
          'd. imman',
          'imman',
          'vidyasagar',
          'dhanush',
          'vijay antony',
          'hiphop tamizha',
          's.p. balasubrahmanyam',
          'sid sriram',
          'karthik',
          'jonita gandhi',
          'pradeep kumar',
          'shashaa tirupati',
          'sean roldan',
          'saindhavi',
          'leon james',
          'vivek mervin',
          'darbuka siva',
        ],
        'Hindi': <String>[
          'arijit singh',
          'pritam',
          'shreya ghoshal',
          'sonu nigam',
          'atif aslam',
          'vishal-shekhar',
          'vishal dadlani',
          'shekhar ravjiani',
          'amit trivedi',
          'armaan malik',
          'neha kakkar',
          'jubin nautiyal',
          'mithoon',
          'sachin-jigar',
          'tanishk bagchi',
          'mohit chauhan',
          'udit narayan',
          'alka yagnik',
          'kumar sanu',
          'badshah',
          'sachet-parampara',
          'darshan raval',
          'papon',
          'rashid khan',
        ],
        'Malayalam': <String>[
          'sushin shyam',
          'deepak dev',
          'gopi sundar',
          'shaan rahman',
          'vineeth sreenivasan',
          'k.s. chithra',
          'ks chithra',
          'k.j. yesudas',
          'yesudas',
          'jakes bejoy',
          'hesham abdul wahab',
          'vishnu vijay',
          'rex vijayan',
          'm. jayachandran',
        ],
        'Telugu': <String>[
          'thaman s',
          's. thaman',
          'thaman',
          'devi sri prasad',
          'm.m. keeravani',
          'keeravani',
          'mickey j meyer',
          'mani sharma',
          'anup rubens',
          'vivek sagar',
          'bheems ceciroleo',
        ],
        'Kannada': <String>[
          'charan raj',
          'b. ajaneesh loknath',
          'ajaneesh loknath',
          'arjun janya',
          'v. harikrishna',
          'hamsalekha',
          'raghu dixit',
        ],
        'Punjabi': <String>[
          'ap dhillon',
          'diljit dosanjh',
          'karan aujla',
          'shubh',
          'sidhu moose wala',
          'guru randhawa',
          'harrdy sandhu',
          'ammy virk',
          'b praak',
        ],
        'Urdu': <String>[
          'ali sethi',
          'nusrat fateh ali khan',
          'rahat fateh ali khan',
          'kaifi khalil',
          'asfar hussain',
        ],
        'English': <String>[
          'the weeknd',
          'taylor swift',
          'ed sheeran',
          'dua lipa',
          'billie eilish',
          'coldplay',
          'drake',
          'post malone',
          'imagine dragons',
          'bruno mars',
          'justin bieber',
          'ariana grande',
          'sabrina carpenter',
          'olivia rodrigo',
          'charlie puth',
          'eminem',
          'kendrick lamar',
          'phoebe bridgers',
          'harry styles',
        ],
      };

  static const Map<String, List<String>> _defaultPeerArtists =
      <String, List<String>>{
        'Tamil': <String>[
          'Anirudh Ravichander',
          'A.R. Rahman',
          'Yuvan Shankar Raja',
          'Harris Jayaraj',
        ],
        'Hindi': <String>[
          'Arijit Singh',
          'Pritam',
          'Shreya Ghoshal',
          'Amit Trivedi',
        ],
        'Malayalam': <String>[
          'Sushin Shyam',
          'Shaan Rahman',
          'Gopi Sundar',
          'Deepak Dev',
        ],
        'Telugu': <String>[
          'Thaman S',
          'Devi Sri Prasad',
          'M.M. Keeravani',
          'Mickey J Meyer',
        ],
        'Kannada': <String>[
          'Charan Raj',
          'Arjun Janya',
          'Ajaneesh Loknath',
          'V. Harikrishna',
        ],
        'Punjabi': <String>[
          'Diljit Dosanjh',
          'AP Dhillon',
          'Karan Aujla',
          'Shubh',
        ],
        'Urdu': <String>[
          'Ali Sethi',
          'Atif Aslam',
          'Rahat Fateh Ali Khan',
          'Kaifi Khalil',
        ],
      };

  /// Normalizes a catalog language value (e.g. `'tamil'` / `'ta'`) to a
  /// canonical label (`'Tamil'`), or `''` when unknown.
  static String normalizeLanguage(String? raw) {
    final String clean = raw?.trim().toLowerCase() ?? '';
    if (clean.isEmpty) {
      return '';
    }
    return _canonicalAliases[clean] ?? '';
  }

  /// Detects a song's musical language from [explicitLanguage], Unicode script,
  /// title/album cues, and artist/composer dictionaries.
  ///
  /// When [fallbackLatinToEnglish] is `true` (for general Taste Profile summaries
  /// across saved library songs), pure-Latin unknown tracks default to `'English'`.
  /// Leave [fallbackLatinToEnglish] `false` for strict Up Next language locking so
  /// transliterated Indian songs (e.g. `"Munbe Vaa"`) stay neutral unless matched.
  static String detect({
    String? explicitLanguage,
    required String title,
    String? artist,
    String? album,
    bool fallbackLatinToEnglish = false,
  }) {
    final String normalizedTag = normalizeLanguage(explicitLanguage);
    if (normalizedTag.isNotEmpty) {
      return normalizedTag;
    }

    final String combined = '$title ${artist ?? ''} ${album ?? ''}';
    final String scriptLang = _detectUnicodeScript(combined);
    if (scriptLang.isNotEmpty) {
      return scriptLang;
    }

    final String artistLang = _detectKnownArtist(artist ?? '');
    if (artistLang.isNotEmpty) {
      return artistLang;
    }

    final String cueLang = _detectKeywordCue(combined);
    if (cueLang.isNotEmpty) {
      return cueLang;
    }

    if (fallbackLatinToEnglish && RegExp(r'[A-Za-z]').hasMatch(combined)) {
      return 'English';
    }
    return '';
  }

  /// Returns `true` when [artistText] matches our dictionary for [language].
  static bool isStrongArtistMatch(String artistText, String language) {
    final String detected = _detectKnownArtist(artistText);
    return detected.isNotEmpty && detected == normalizeLanguage(language);
  }

  /// Returns `true` when [title]/[artist]/[album] clearly belong to a different
  /// language than [expectedLanguage].
  static bool hasConflictingLanguageCue({
    required String expectedLanguage,
    required String title,
    String? artist,
    String? album,
  }) {
    final String expected = normalizeLanguage(expectedLanguage);
    if (expected.isEmpty) {
      return false;
    }
    final String detected = detect(
      title: title,
      artist: artist,
      album: album,
      fallbackLatinToEnglish: false,
    );
    return detected.isNotEmpty && detected != expected;
  }

  /// Curated peer artists in [language] when the listener has no local history
  /// for that language yet.
  static List<String> defaultPeerArtistsFor(String language) =>
      _defaultPeerArtists[normalizeLanguage(language)] ?? const <String>[];

  static String _detectUnicodeScript(String text) {
    if (RegExp(r'[\u0B80-\u0BFF]').hasMatch(text)) return 'Tamil';
    if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'Hindi';
    if (RegExp(r'[\u0C00-\u0C7F]').hasMatch(text)) return 'Telugu';
    if (RegExp(r'[\u0D00-\u0D7F]').hasMatch(text)) return 'Malayalam';
    if (RegExp(r'[\u0C80-\u0CFF]').hasMatch(text)) return 'Kannada';
    if (RegExp(r'[\u0A00-\u0A7F]').hasMatch(text)) return 'Punjabi';
    if (RegExp(r'[\u0600-\u06FF]').hasMatch(text)) return 'Urdu';
    return '';
  }

  static String _detectKnownArtist(String artistText) {
    final String lower = artistText.trim().toLowerCase();
    if (lower.isEmpty) {
      return '';
    }
    for (final MapEntry<String, List<String>> entry
        in _artistDictionary.entries) {
      for (final String marker in entry.value) {
        if (marker.length <= 3) {
          if (RegExp('\\b${RegExp.escape(marker)}\\b').hasMatch(lower)) {
            return entry.key;
          }
        } else if (lower.contains(marker)) {
          return entry.key;
        }
      }
    }
    return '';
  }

  static String _detectKeywordCue(String text) {
    final String lower = text.toLowerCase();
    if (RegExp(r'\b(tamil|kollywood)\b').hasMatch(lower)) return 'Tamil';
    if (RegExp(r'\b(hindi|bollywood)\b').hasMatch(lower)) return 'Hindi';
    if (RegExp(r'\b(telugu|tollywood)\b').hasMatch(lower)) return 'Telugu';
    if (RegExp(r'\b(malayalam|mollywood)\b').hasMatch(lower)) {
      return 'Malayalam';
    }
    if (RegExp(r'\b(kannada|sandalwood)\b').hasMatch(lower)) return 'Kannada';
    if (RegExp(r'\b(punjabi|bhangra)\b').hasMatch(lower)) return 'Punjabi';
    if (RegExp(r'\b(urdu|qawwali)\b').hasMatch(lower)) return 'Urdu';
    if (RegExp(r'\benglish\b').hasMatch(lower)) return 'English';
    return '';
  }
}
