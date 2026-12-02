import 'dart:math';

import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

DioException withRetryAfter(String value) {
  final options = RequestOptions(path: '/x');
  return DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response<Object?>(
      requestOptions: options,
      statusCode: 503,
      headers: Headers.fromMap({
        'retry-after': [value],
      }),
    ),
  );
}

class FixedRandom implements Random {
  FixedRandom(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  int nextInt(int max) => throw UnimplementedError();
}

DioException error(DioExceptionType type, {int? statusCode}) {
  final options = RequestOptions(path: '/x');
  return DioException(
    requestOptions: options,
    type: type,
    response: statusCode == null
        ? null
        : Response<Object?>(requestOptions: options, statusCode: statusCode),
  );
}

void main() {
  const policy = RetryPolicy();

  group('isRetryable', () {
    test('retries connection problems and timeouts', () {
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
      ]) {
        expect(policy.isRetryable(error(type)), isTrue, reason: '$type');
        expect(policy.isConnectivityError(error(type)), isTrue);
      }
    });

    test('retries temporary server status codes', () {
      for (final code in [408, 429, 502, 503, 504]) {
        final e = error(DioExceptionType.badResponse, statusCode: code);
        expect(policy.isRetryable(e), isTrue, reason: '$code');
        expect(policy.isConnectivityError(e), isFalse);
      }
    });

    test('does not retry client errors or 500', () {
      for (final code in [400, 401, 404, 409, 422, 500]) {
        final e = error(DioExceptionType.badResponse, statusCode: code);
        expect(policy.isRetryable(e), isFalse, reason: '$code');
      }
    });

    test('does not retry a bad response with no status', () {
      expect(policy.isRetryable(error(DioExceptionType.badResponse)), isFalse);
    });

    test('does not retry cancel, bad certificate or unknown', () {
      for (final type in [
        DioExceptionType.cancel,
        DioExceptionType.badCertificate,
        DioExceptionType.unknown,
      ]) {
        expect(policy.isRetryable(error(type)), isFalse, reason: '$type');
      }
    });

    test('uses custom status codes', () {
      const custom = RetryPolicy(retryStatusCodes: {500});
      expect(
        custom.isRetryable(
          error(DioExceptionType.badResponse, statusCode: 500),
        ),
        isTrue,
      );
      expect(
        custom.isRetryable(
          error(DioExceptionType.badResponse, statusCode: 503),
        ),
        isFalse,
      );
    });
  });

  group('delayFor', () {
    test('doubles from the base delay', () {
      expect(policy.delayFor(1), const Duration(seconds: 2));
      expect(policy.delayFor(2), const Duration(seconds: 4));
      expect(policy.delayFor(3), const Duration(seconds: 8));
    });

    test('stops at maxDelay', () {
      expect(policy.delayFor(20), const Duration(minutes: 5));
      expect(policy.delayFor(1000), const Duration(minutes: 5));
    });

    test('is zero before any failure', () {
      expect(policy.delayFor(0), Duration.zero);
    });

    test('caps a base delay that is already above maxDelay', () {
      const big = RetryPolicy(
        baseDelay: Duration(minutes: 10),
        maxDelay: Duration(minutes: 1),
      );
      expect(big.delayFor(1), const Duration(minutes: 1));
    });
  });

  group('nextDelay', () {
    test('jitter still spreads waits once they reach maxDelay', () {
      RetryPolicy capped(double roll) => RetryPolicy(
            baseDelay: const Duration(minutes: 5),
            random: FixedRandom(roll),
          );

      expect(capped(0).nextDelay(1), const Duration(minutes: 4));
      expect(capped(0.6).nextDelay(1), const Duration(minutes: 4, seconds: 36));
      expect(capped(0.9).nextDelay(1), const Duration(minutes: 4, seconds: 54));
      expect(capped(1).nextDelay(1), const Duration(minutes: 5));
    });

    test('with no jitter equals delayFor', () {
      const exact = RetryPolicy(jitter: 0);
      expect(exact.nextDelay(1), const Duration(seconds: 2));
      expect(exact.nextDelay(3), const Duration(seconds: 8));
    });

    test('varies by up to the jitter fraction either way', () {
      final low = RetryPolicy(random: FixedRandom(0));
      final high = RetryPolicy(random: FixedRandom(1));
      final middle = RetryPolicy(random: FixedRandom(0.5));

      expect(low.nextDelay(1), const Duration(milliseconds: 1600));
      expect(high.nextDelay(1), const Duration(milliseconds: 2400));
      expect(middle.nextDelay(1), const Duration(seconds: 2));
    });

    test('jitter never goes above maxDelay', () {
      final policy = RetryPolicy(
        baseDelay: const Duration(minutes: 5),
        random: FixedRandom(1),
      );
      expect(policy.nextDelay(1), const Duration(minutes: 5));
    });

    test('is zero before any failure', () {
      expect(const RetryPolicy().nextDelay(0), Duration.zero);
    });

    test('waits at least as long as Retry-After asks', () {
      const policy = RetryPolicy(jitter: 0);
      expect(
        policy.nextDelay(1, error: withRetryAfter('120')),
        const Duration(seconds: 120),
      );
    });

    test('keeps the backoff when Retry-After asks for less', () {
      const policy = RetryPolicy(jitter: 0);
      expect(
        policy.nextDelay(3, error: withRetryAfter('1')),
        const Duration(seconds: 8),
      );
    });

    test('caps Retry-After at maxRetryAfter, even above maxDelay', () {
      const policy = RetryPolicy(jitter: 0);
      expect(
        policy.nextDelay(1, error: withRetryAfter('99999')),
        const Duration(hours: 1),
      );
      expect(
        policy.nextDelay(1, error: withRetryAfter('600')),
        const Duration(minutes: 10),
      );
    });

    test('ignores Retry-After when respectRetryAfter is off', () {
      const policy = RetryPolicy(jitter: 0, respectRetryAfter: false);
      expect(
        policy.nextDelay(1, error: withRetryAfter('120')),
        const Duration(seconds: 2),
      );
    });
  });

  group('retryAfter', () {
    final now = DateTime.utc(2026, 12, 1, 9);

    test('reads seconds', () {
      expect(
        RetryPolicy.retryAfter(withRetryAfter(' 30 ')),
        const Duration(seconds: 30),
      );
    });

    test('reads an HTTP date', () {
      expect(
        RetryPolicy.retryAfter(
          withRetryAfter('Tue, 01 Dec 2026 09:05:00 GMT'),
          now: now,
        ),
        const Duration(minutes: 5),
      );
    });

    test('a past date or negative seconds means no wait', () {
      expect(
        RetryPolicy.retryAfter(
          withRetryAfter('Tue, 01 Dec 2026 08:00:00 GMT'),
          now: now,
        ),
        Duration.zero,
      );
      expect(RetryPolicy.retryAfter(withRetryAfter('-5')), Duration.zero);
    });

    test('returns null when missing or unreadable', () {
      expect(RetryPolicy.retryAfter(null), isNull);
      expect(RetryPolicy.retryAfter(error(DioExceptionType.cancel)), isNull);
      expect(RetryPolicy.retryAfter(withRetryAfter('')), isNull);
      expect(RetryPolicy.retryAfter(withRetryAfter('soon')), isNull);
    });
  });
}
