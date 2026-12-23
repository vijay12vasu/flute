import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:flute/core/audio_metadata/audio_tag_parser.dart';

Uint8List _buildId3v24Frame(String id, String text, {int encoding = 3}) {
  final List<int> textBytes = encoding == 3
      ? utf8.encode(text)
      : latin1.encode(text);
  final List<int> payload = <int>[encoding, ...textBytes];
  final int size = payload.length;
  return Uint8List.fromList(<int>[
    ...latin1.encode(id),
    (size >> 21) & 0x7F,
    (size >> 14) & 0x7F,
    (size >> 7) & 0x7F,
    size & 0x7F,
    0,
    0,
    ...payload,
  ]);
}

Uint8List _buildId3v24Tag(List<Uint8List> frames) {
  final BytesBuilder body = BytesBuilder();
  for (final Uint8List frame in frames) {
    body.add(frame);
  }
  final Uint8List bodyBytes = body.takeBytes();
  final int size = bodyBytes.length;
  return Uint8List.fromList(<int>[
    0x49, 0x44, 0x33, // ID3
    4, 0, // v2.4
    0, // flags
    (size >> 21) & 0x7F,
    (size >> 14) & 0x7F,
    (size >> 7) & 0x7F,
    size & 0x7F,
    ...bodyBytes,
  ]);
}

Uint8List _mp4Box(String type, List<int> payload) {
  final int total = 8 + payload.length;
  return Uint8List.fromList(<int>[
    (total >> 24) & 0xFF,
    (total >> 16) & 0xFF,
    (total >> 8) & 0xFF,
    total & 0xFF,
    ...latin1.encode(type),
    ...payload,
  ]);
}

Uint8List _mp4TextAtom(String itemType, String value) {
  final List<int> utf8Bytes = utf8.encode(value);
  final Uint8List dataBox = _mp4Box('data', <int>[
    0, 0, 0, 1, // UTF-8
    0, 0, 0, 0, // locale
    ...utf8Bytes,
  ]);
  return _mp4Box(itemType, dataBox);
}

void main() {
  group('AudioTagParser', () {
    test('parses ID3v2.4 TIT2, TPE1, and TALB frames', () {
      final Uint8List bytes = _buildId3v24Tag(<Uint8List>[
        _buildId3v24Frame('TIT2', 'Electric Horizon'),
        _buildId3v24Frame('TPE1', 'Aurora Echo'),
        _buildId3v24Frame('TALB', 'Midnight Ink LP'),
      ]);

      final ParsedAudioMetadata meta = AudioTagParser.parse(
        headerBytes: bytes,
        fileName: 'track_01.mp3',
      );

      expect(meta.title, 'Electric Horizon');
      expect(meta.artist, 'Aurora Echo');
      expect(meta.album, 'Midnight Ink LP');
    });

    test('parses MP4/M4A moov/udta/meta/ilst metadata atoms', () {
      final Uint8List ilst = _mp4Box('ilst', <int>[
        ..._mp4TextAtom('\u00A9nam', 'Glass Pulse'),
        ..._mp4TextAtom('\u00A9ART', 'Kestrel'),
        ..._mp4TextAtom('\u00A9alb', 'Deep Sky'),
      ]);
      final Uint8List meta = _mp4Box('meta', <int>[0, 0, 0, 0, ...ilst]);
      final Uint8List udta = _mp4Box('udta', meta);
      final Uint8List moov = _mp4Box('moov', udta);
      final Uint8List ftyp = _mp4Box(
        'ftyp',
        latin1.encode('M4A \x00\x00\x00\x00'),
      );
      final Uint8List bytes = Uint8List.fromList(<int>[...ftyp, ...moov]);

      final ParsedAudioMetadata metaResult = AudioTagParser.parse(
        headerBytes: bytes,
        fileName: 'fallback.m4a',
      );

      expect(metaResult.title, 'Glass Pulse');
      expect(metaResult.artist, 'Kestrel');
      expect(metaResult.album, 'Deep Sky');
    });

    test(
      'formats filenames cleanly with track number stripping & Artist - Title',
      () {
        final ParsedAudioMetadata meta1 = AudioTagParser.parse(
          headerBytes: Uint8List(0),
          fileName:
              '/storage/emulated/0/Music/03 - Solaris - Midnight_Aurora.mp3',
        );
        expect(meta1.artist, 'Solaris');
        expect(meta1.title, 'Midnight Aurora');
        expect(meta1.album, isNull);

        final ParsedAudioMetadata meta2 = AudioTagParser.parse(
          headerBytes: Uint8List(0),
          fileName: '24K_Magic.mp3',
        );
        expect(meta2.title, '24K Magic');
        expect(meta2.artist, isNull);
      },
    );

    test('handles truncated or malformed header bytes without throwing', () {
      final Uint8List corruptedId3 = Uint8List.fromList(<int>[
        0x49, 0x44, 0x33, // ID3
        4, 0, 0,
        0x7F, 0x7F, 0x7F, 0x7F, // huge tag size
        0x54, 0x49, 0x54, 0x32, // TIT2
        0x00, 0x00, 0x05, 0x00, // truncated frame
      ]);

      final ParsedAudioMetadata parsed = AudioTagParser.parse(
        headerBytes: corruptedId3,
        fileName: '01 - Safe_Fallback.mp3',
      );

      expect(parsed.title, 'Safe Fallback');
    });

    test('AudioTagParser reads at most 64KB header slice from disk', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'flute_tag_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final File file = File('${tempDir.path}/local_song.mp3');
      final Uint8List id3 = _buildId3v24Tag(<Uint8List>[
        _buildId3v24Frame('TIT2', 'Stream Ready'),
        _buildId3v24Frame('TPE1', 'Local Picker'),
      ]);
      // Pad beyond 64KB to verify only the header slice is needed.
      final Uint8List padded = Uint8List(80 * 1024);
      padded.setRange(0, id3.length, id3);
      await file.writeAsBytes(padded);

      final BytesBuilder builder = BytesBuilder(copy: false);
      await for (final List<int> chunk in file.openRead(
        0,
        AudioTagParser.defaultHeaderBytes,
      )) {
        builder.add(chunk);
      }
      final ParsedAudioMetadata parsed = AudioTagParser.parse(
        headerBytes: builder.takeBytes(),
        fileName: 'local_song.mp3',
      );
      expect(parsed.title, 'Stream Ready');
      expect(parsed.artist, 'Local Picker');
    });
  });
}
