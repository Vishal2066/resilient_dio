import 'dart:math';

import 'package:dio/dio.dart';
import 'package:http_parser/http_parser.dart';

final Random _sharedRandom = Random();

/// Decides which failures are worth retrying and how long to wait.
class RetryPolicy {
  /// Creates a retry policy.
  const RetryPolicy({
    this.maxAttempts = 5,
    this.baseDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(minutes: 5),
    this.retryStatusCodes = const {408, 429, 502, 503, 504},
    this.jitter = 0.2,
    this.respectRetryAfter = true,
    this.maxRetryAfter = const Duration(hours: 1),
    this.random,
  })  : assert(maxAttempts > 0, 'maxAttempts must be at least 1'),
        assert(jitter >= 0 && jitter <= 1, 'jitter must be between 0 and 1');

  /// Replay attempts before a request becomes a dead letter.
  final int maxAttempts;

  /// Wait after the first failed replay. Doubles after each failure.
  final Duration baseDelay;

  /// Upper limit for the wait between attempts.
  final Duration maxDelay;

  /// HTTP status codes treated as temporary server problems.
  final Set<int> retryStatusCodes;

  /// How much [nextDelay] varies each wait, as a fraction (0 to 1).
  ///
  /// With the default 0.2, a 10 s wait becomes anything from 8 s to 12 s.
  /// At [maxDelay] it becomes anything from 80% to 100% of [maxDelay].
  /// This spreads out retries from many devices that went offline together,
  /// so they don't all hit the server at the same moment. Use 0 for exact
  /// waits.
  final double jitter;

  /// Whether to wait at least as long as a `Retry-After` response header
  /// asks (seconds or an HTTP date), up to [maxRetryAfter].
  ///
  /// Applies to every retryable response that has the header, not only 429
  /// and 503. Each such wait still counts as one of [maxAttempts].
  final bool respectRetryAfter;

  /// Longest wait a `Retry-After` header can ask for. It may be longer than
  /// [maxDelay], because the server knows best when it will be ready.
  final Duration maxRetryAfter;

  /// Random source for [jitter]. For tests; defaults to a shared [Random].
  final Random? random;

  /// Whether [error] is temporary, so the request should be kept.
  bool isRetryable(DioException error) {
    if (isConnectivityError(error)) return true;
    if (error.type == DioExceptionType.badResponse) {
      final code = error.response?.statusCode;
      return code != null && retryStatusCodes.contains(code);
    }
    return false;
  }

  /// Whether [error] means the server could not be reached at all.
  ///
  /// When this happens during a flush, the queue stops early: the rest of
  /// the requests would fail the same way.
  bool isConnectivityError(DioException error) =>
      _connectivityTypes.contains(error.type);

  static const _connectivityTypes = {
    DioExceptionType.connectionError,
    DioExceptionType.connectionTimeout,
    DioExceptionType.sendTimeout,
    DioExceptionType.receiveTimeout,
  };

  /// The wait the queue uses before the next attempt.
  ///
  /// Starts from [delayFor], varies it by [jitter] (never above [maxDelay]),
  /// then, if [respectRetryAfter] is on and [error]'s response has a
  /// `Retry-After` header, waits at least that long (up to [maxRetryAfter]).
  /// [now] is used to read an HTTP-date header; it defaults to the current
  /// time.
  Duration nextDelay(
    int failedAttempts, {
    DioException? error,
    DateTime? now,
  }) {
    var delay = delayFor(failedAttempts);
    if (jitter > 0 && delay > Duration.zero) {
      // Pick evenly between -jitter and +jitter, but cut the top at
      // maxDelay *before* picking, so waits at the cap still spread out
      // below it instead of piling up exactly on maxDelay.
      final base = delay.inMicroseconds;
      final low = base * (1 - jitter);
      final high = min(base * (1 + jitter), maxDelay.inMicroseconds.toDouble());
      final roll = (random ?? _sharedRandom).nextDouble();
      delay = Duration(microseconds: (low + roll * (high - low)).round());
    }

    final asked = respectRetryAfter ? retryAfter(error, now: now) : null;
    if (asked == null) return delay;
    final capped = asked > maxRetryAfter ? maxRetryAfter : asked;
    return capped > delay ? capped : delay;
  }

  /// The wait asked for by [error]'s `Retry-After` header, if any.
  ///
  /// Accepts a number of seconds (`120`) or an HTTP date
  /// (`Wed, 21 Oct 2026 07:28:00 GMT`). A date in the past gives
  /// [Duration.zero]. Returns `null` if there is no header or it can't be
  /// read.
  static Duration? retryAfter(DioException? error, {DateTime? now}) {
    final value = error?.response?.headers.value('retry-after')?.trim();
    if (value == null || value.isEmpty) return null;

    final seconds = int.tryParse(value);
    if (seconds != null) {
      return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
    }

    try {
      final at = parseHttpDate(value);
      final wait = at.difference(now ?? DateTime.now());
      return wait.isNegative ? Duration.zero : wait;
    } on FormatException {
      return null;
    }
  }

  /// Wait before the next attempt, after [failedAttempts] failures, without
  /// jitter or `Retry-After`.
  ///
  /// Grows as `baseDelay * 2^(failedAttempts - 1)` and stops at [maxDelay].
  Duration delayFor(int failedAttempts) {
    if (failedAttempts < 1) return Duration.zero;
    var delay = baseDelay;
    for (var i = 1; i < failedAttempts; i++) {
      delay *= 2;
      if (delay >= maxDelay) return maxDelay;
    }
    return delay > maxDelay ? maxDelay : delay;
  }
}
