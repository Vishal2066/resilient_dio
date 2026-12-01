import 'package:dio/dio.dart';

import 'exceptions.dart';
import 'ids.dart';
import 'queued_request.dart';
import 'request_queue.dart';

/// Saves failed write requests to a [RequestQueue].
///
/// * Before a write is sent, it gets an idempotency key header (unless it
///   already has one, or [RequestQueue.idempotencyHeader] is `null`), so the
///   server can drop duplicates on retry.
/// * When a write fails with an error the [RequestQueue.policy] calls
///   retryable, it is queued and the caller receives a [DioException] whose
///   `error` is a [RequestQueuedException]. Check `e.isQueued`.
/// * Reads (`GET`, `HEAD`) and anything else outside [queueableMethods] pass
///   through untouched.
class OfflineQueueInterceptor extends Interceptor {
  /// Creates the interceptor for [queue].
  ///
  /// [idGenerator] is for tests; by default ids are random 128-bit hex.
  OfflineQueueInterceptor(
    this.queue, {
    this.queueableMethods = const {'POST', 'PUT', 'PATCH', 'DELETE'},
    String Function()? idGenerator,
  }) : _newId = idGenerator ?? randomId;

  /// The queue failed requests are saved to.
  final RequestQueue queue;

  /// HTTP methods (upper case) that may be queued.
  final Set<String> queueableMethods;

  final String Function() _newId;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final header = queue.idempotencyHeader;
    if (header != null &&
        _handles(options) &&
        options.headers[header] == null) {
      options.headers[header] = _newId();
    }
    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    if (!_handles(options) || !queue.policy.isRetryable(err)) {
      handler.next(err);
      return;
    }

    final header = queue.idempotencyHeader;
    final key = header == null ? null : options.headers[header]?.toString();
    final request = QueuedRequest.tryFromRequestOptions(
      options,
      id: _newId(),
      idempotencyKey: key ?? _newId(),
      createdAt: queue.now(),
      excludeHeaders: queue.excludedHeaders,
    );
    if (request == null) {
      handler.next(err);
      return;
    }

    try {
      await queue.enqueue(request);
    } on Object {
      handler.next(err);
      return;
    }

    handler.reject(
      DioException(
        requestOptions: options,
        response: err.response,
        type: err.type,
        error: RequestQueuedException(request, err),
        stackTrace: err.stackTrace,
        message: 'Request queued for retry (id ${request.id})',
      ),
    );
  }

  bool _handles(RequestOptions options) {
    if (options.extra[ResilientDioExtra.replay] == true) return false;
    if (options.extra[ResilientDioExtra.skipQueue] == true) return false;
    return queueableMethods.contains(options.method.toUpperCase());
  }
}
