import 'dart:convert';
import 'dart:io' as io;

/// Compact, portable metadata encoding for Flute playlist sharing.
/// Audio bytes and private provider credentials are never included.
class PlaylistShareCodec {
  PlaylistShareCodec._();

  static const String prefix = 'FLUTE-PL:';

  static String encode({
    required String name,
    required List<PlaylistShareEntry> tracks,
  }) {
    final payload = jsonEncode(<String, Object>{
      'v': 1,
      'name': name,
      'tracks': tracks.map((e) => e.toJson()).toList(growable: false),
    });
    final compressed = io.gzip.encode(utf8.encode(payload));
    return '$prefix${base64Url.encode(compressed).replaceAll('=', '')}';
  }

  static PlaylistSharePayload decode(String code) {
    if (!code.trimLeft().startsWith(prefix)) {
      throw const FormatException('Not an Flute playlist code.');
    }
    final encoded = code.trim().substring(prefix.length);
    final bytes = base64Url.decode(base64Url.normalize(encoded));
    final decoded = jsonDecode(utf8.decode(io.gzip.decode(bytes)));
    if (decoded is! Map<String, Object?> || decoded['v'] != 1) {
      throw const FormatException('Unsupported Flute playlist code.');
    }
    final name = decoded['name'];
    final rawTracks = decoded['tracks'];
    if (name is! String || rawTracks is! List<Object?>) {
      throw const FormatException('Invalid Flute playlist code.');
    }
    return PlaylistSharePayload(
      name: name,
      tracks: rawTracks
          .whereType<Map<String, Object?>>()
          .map(PlaylistShareEntry.fromJson)
          .toList(growable: false),
    );
  }
}

class PlaylistShareEntry {
  const PlaylistShareEntry({
    required this.title,
    this.artist,
    this.durationMs,
    this.provider,
    this.trackKey,
  });

  final String title;
  final String? artist;
  final int? durationMs;
  final String? provider;
  final String? trackKey;

  Map<String, Object?> toJson() => <String, Object?>{
    't': title,
    'a': artist,
    'd': durationMs,
    'p': provider,
    'k': trackKey,
  };

  static PlaylistShareEntry fromJson(Map<String, Object?> json) {
    final title = json['t'];
    if (title is! String) throw const FormatException('Invalid track entry.');
    return PlaylistShareEntry(
      title: title,
      artist: json['a'] is String ? json['a'] as String : null,
      durationMs: json['d'] is int ? json['d'] as int : null,
      provider: json['p'] is String ? json['p'] as String : null,
      trackKey: json['k'] is String ? json['k'] as String : null,
    );
  }
}

class PlaylistSharePayload {
  const PlaylistSharePayload({required this.name, required this.tracks});
  final String name;
  final List<PlaylistShareEntry> tracks;
}
