import 'package:flutter_test/flutter_test.dart';

import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/utils/rate_limited_executor.dart';

void main() {
  group('RateLimitedExecutor', () {
    test('caps concurrent in-flight requests at maxConcurrent = 5', () async {
      int active = 0;
      int peakActive = 0;

      final RateLimitedExecutor executor = RateLimitedExecutor(
        maxConcurrent: 5,
        delayFn: (_) async {},
      );

      final List<int> items = List<int>.generate(20, (int i) => i);
      final List<int?> results = await executor.runAll<int, int>(
        items: items,
        task: (int item) async {
          active += 1;
          if (active > peakActive) {
            peakActive = active;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active -= 1;
          return item * 2;
        },
      );

      expect(peakActive, lessThanOrEqualTo(5));
      expect(peakActive, 5);
      expect(results.length, 20);
      expect(results.first, 0);
      expect(results.last, 38);
    });

    test(
      'applies exponential backoff on 429/503 and isolates errors',
      () async {
        final List<Duration> recordedDelays = <Duration>[];
        int attemptsForRateLimited = 0;

        final RateLimitedExecutor executor = RateLimitedExecutor(
          maxConcurrent: 5,
          maxRetries: 3,
          initialBackoff: const Duration(milliseconds: 100),
          delayFn: (Duration delay) async => recordedDelays.add(delay),
        );

        final List<String?> results = await executor.runAll<String, String>(
          items: const <String>['retry-twice', 'always-fails', 'ok'],
          task: (String item) async {
            if (item == 'retry-twice') {
              attemptsForRateLimited += 1;
              if (attemptsForRateLimited < 3) {
                throw const CloudStorageException(
                  'Rate limit exceeded (429)',
                  code: 'gdrive_api_429',
                );
              }
              return 'recovered';
            }
            if (item == 'always-fails') {
              throw const CloudStorageException(
                'Service unavailable (503)',
                code: 'gdrive_api_503',
              );
            }
            return 'done';
          },
        );

        expect(attemptsForRateLimited, 3);
        // 2 retries for 'retry-twice' (100ms, 200ms) + 3 retries for 'always-fails' (100ms, 200ms, 400ms)
        expect(
          recordedDelays
              .where((Duration d) => d == const Duration(milliseconds: 100))
              .length,
          2,
        );
        expect(
          recordedDelays
              .where((Duration d) => d == const Duration(milliseconds: 200))
              .length,
          2,
        );
        expect(
          recordedDelays
              .where((Duration d) => d == const Duration(milliseconds: 400))
              .length,
          1,
        );
        expect(results, <String?>['recovered', null, 'done']);
      },
    );
  });
}
