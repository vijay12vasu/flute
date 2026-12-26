import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flute/core/services/playlist_share_codec.dart';
import 'package:flute/online_music/shared_http_client.dart';

void main() {
  test('Playlist Import Code FLUTE-PL round-trips playlist metadata', () {
    final String code = PlaylistShareCodec.encode(
      name: 'Road Songs',
      tracks: const <PlaylistShareEntry>[
        PlaylistShareEntry(
          title: 'Open Road',
          artist: 'The Drivers',
          durationMs: 185000,
          provider: 'jiosaavn',
          trackKey: 'abc123',
        ),
      ],
    );
    expect(code, startsWith('FLUTE-PL:'));
    final payload = PlaylistShareCodec.decode(code);
    expect(payload.name, 'Road Songs');
    expect(payload.tracks.single.title, 'Open Road');
    expect(payload.tracks.single.artist, 'The Drivers');
    expect(payload.tracks.single.trackKey, 'abc123');
  });

  test('stale shared HTTP socket retries once on a fresh client', () async {
    int attempts = 0;
    final String result = await retryOnceWithFreshHttpClient<String>(() async {
      attempts++;
      if (attempts == 1) throw const SocketException('stale socket');
      return 'recovered';
    });
    expect(result, 'recovered');
    expect(attempts, 2);
  });

  test('SharedHttpClientPool acquires persistent client and swaps cleanly on reset', () {
    final client1 = SharedHttpClientPool.instance.acquire();
    final client2 = SharedHttpClientPool.instance.acquire();
    expect(identical(client1, client2), isTrue);

    SharedHttpClientPool.instance.reset();
    final client3 = SharedHttpClientPool.instance.acquire();
    expect(identical(client1, client3), isFalse);
    SharedHttpClientPool.instance.close();
  });
}
