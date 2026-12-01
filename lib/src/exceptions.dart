import 'package:dio/dio.dart';

import 'queued_request.dart';

/// Set as [DioException.error] when a failed request was queued.
///
/// The request may not have reached the server. After a timeout or a 502 or
/// 504 the server may already have processed it, which is why every attempt
/// carries the same idempotency key. It will be sent again by a later flush.
class RequestQueuedException implements Exception {
  /// Creates the exception for [request], which failed with [cause].
  const RequestQueuedException(this.request, this.cause);

  /// The saved request.
  final QueuedRequest request;

  /// The original failure.
  final DioException cause;

  @override
  String toString() =>
      'RequestQueuedException: ${request.method} ${request.uri} was queued '
      '(id ${request.id}) after ${cause.type.name}';
}

/// Helpers for telling queued failures apart from real ones.
extension QueuedDioException on DioException {
  /// Whether this failure was saved to the queue for a later retry.
  bool get isQueued => error is RequestQueuedException;

  /// The queued request, or `null` if this failure was not queued.
  QueuedRequest? get queuedRequest {
    final error = this.error;
    return error is RequestQueuedException ? error.request : null;
  }
}
