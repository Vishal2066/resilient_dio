import 'package:dio/dio.dart';

/// Decides which failures are worth retrying and how long to wait.
class RetryPolicy {
  /// Creates a retry policy.
  const RetryPolicy({
    this.maxAttempts = 5,
    this.baseDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(minutes: 5),
    this.retryStatusCodes = const {408, 429, 502, 503, 504},
  }) : assert(maxAttempts > 0, 'maxAttempts must be at least 1');

  /// Replay attempts before a request becomes a dead letter.
  final int maxAttempts;

  /// Wait after the first failed replay. Doubles after each failure.
  final Duration baseDelay;

  /// Upper limit for the wait between attempts.
  final Duration maxDelay;

  /// HTTP status codes treated as temporary server problems.
  final Set<int> retryStatusCodes;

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
  bool isConnectivityError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return true;
      case DioExceptionType.badResponse:
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        return false;
    }
  }

  /// Wait before the next attempt, after [failedAttempts] failures.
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
