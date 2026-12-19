import 'dart:async';

/// Executes asynchronous tasks with bounded concurrency and exponential backoff
/// on transient rate-limit / service-unavailable errors (HTTP 429 / 503).
class RateLimitedExecutor {
  /// Creates a [RateLimitedExecutor].
  RateLimitedExecutor({
    this.maxConcurrent = 5,
    this.maxRetries = 3,
    this.initialBackoff = const Duration(milliseconds: 400),
    Future<void> Function(Duration duration)? delayFn,
  }) : assert(maxConcurrent > 0, 'maxConcurrent must be positive'),
       assert(maxRetries >= 0, 'maxRetries must be non-negative'),
       _delayFn = delayFn ?? Future<void>.delayed;

  /// Maximum number of tasks allowed in flight simultaneously.
  final int maxConcurrent;

  /// Maximum retry attempts after an initial rate-limit failure.
  final int maxRetries;

  /// Base delay doubled on each retry attempt.
  final Duration initialBackoff;

  final Future<void> Function(Duration duration) _delayFn;

  /// Runs [items] through [task] respecting [maxConcurrent] and retrying
  /// items when [shouldRetry] returns `true` (defaults to HTTP 429 / 503 checks).
  ///
  /// Individual item failures after retries are swallowed if [ignoreItemErrors]
  /// is `true` so one bad file cannot abort a batch sync.
  Future<List<R?>> runAll<T, R>({
    required List<T> items,
    required Future<R> Function(T item) task,
    bool Function(Object error)? shouldRetry,
    bool ignoreItemErrors = true,
  }) async {
    if (items.isEmpty) {
      return const <Never>[];
    }

    final bool Function(Object error) retryPredicate =
        shouldRetry ?? isRateLimitOrTransientError;
    final List<R?> results = List<R?>.filled(items.length, null);
    int nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        final int current = nextIndex;
        if (current >= items.length) {
          return;
        }
        nextIndex += 1;

        try {
          results[current] = await _runWithBackoff(
            () => task(items[current]),
            retryPredicate,
          );
        } catch (_) {
          if (!ignoreItemErrors) {
            rethrow;
          }
        }
      }
    }

    final int workerCount = items.length < maxConcurrent
        ? items.length
        : maxConcurrent;
    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
    return results;
  }

  Future<R> _runWithBackoff<R>(
    Future<R> Function() operation,
    bool Function(Object error) shouldRetry,
  ) async {
    int attempt = 0;
    Duration delay = initialBackoff;

    while (true) {
      try {
        return await operation();
      } catch (error) {
        if (attempt >= maxRetries || !shouldRetry(error)) {
          rethrow;
        }
        await _delayFn(delay);
        attempt += 1;
        delay *= 2;
      }
    }
  }

  /// Default predicate recognizing Google Drive / HTTP 429 and 503 errors.
  static bool isRateLimitOrTransientError(Object error) {
    final String text = error.toString().toLowerCase();
    return text.contains('429') ||
        text.contains('503') ||
        text.contains('rate_limit') ||
        text.contains('ratelimitexceeded') ||
        text.contains('userratelimitexceeded') ||
        text.contains('too many requests') ||
        text.contains('service unavailable');
  }
}
