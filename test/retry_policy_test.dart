import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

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
}
