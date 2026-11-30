import 'package:dio/dio.dart';

import 'queued_request.dart';
import 'retry_policy.dart';
import 'storage/queue_storage.dart';

/// Keys this package reads from [RequestOptions.extra].
abstract final class ResilientDioExtra {
  /// Set on requests sent by [RequestQueue.flush]. They are never queued
  /// again by the interceptor, because the queue already tracks them.
  static const replay = 'resilient_dio.replay';

  /// Set to `true` on a request to keep it out of the queue.
  static const skipQueue = 'resilient_dio.skip_queue';
}

/// Counts from one [RequestQueue.flush].
class FlushResult {
  /// Creates a flush result.
  const FlushResult({
    this.sent = 0,
    this.retryLater = 0,
    this.dead = 0,
    this.notDue = 0,
    this.stoppedOffline = false,
  });

  /// Requests delivered and removed from the queue.
  final int sent;

  /// Requests that failed again and will be retried after a delay.
  final int retryLater;

  /// Requests moved to the dead-letter list during this flush.
  final int dead;

  /// Requests skipped because their wait has not finished yet.
  final int notDue;

  /// `true` when the flush stopped early because the server was unreachable.
  final bool stoppedOffline;

  @override
  String toString() => 'FlushResult(sent: $sent, retryLater: $retryLater, '
      'dead: $dead, notDue: $notDue, stoppedOffline: $stoppedOffline)';
}

/// Stores failed requests and sends them again.
///
/// Call [flush] when connectivity returns, when the app resumes, or on a
/// timer. Only one flush runs at a time; calling [flush] during a flush
/// returns the running one.
class RequestQueue {
  /// Creates a queue that sends requests through [dio].
  ///
  /// [clock] is for tests; it defaults to [DateTime.now].
  RequestQueue({
    required this.storage,
    required Dio dio,
    this.policy = const RetryPolicy(),
    this.idempotencyHeader = 'Idempotency-Key',
    DateTime Function()? clock,
  })  : _dio = dio,
        _clock = clock ?? DateTime.now;

  /// Where requests are kept.
  final QueueStorage storage;

  /// Which failures to retry and how long to wait.
  final RetryPolicy policy;

  /// Header that carries [QueuedRequest.idempotencyKey] on every attempt.
  final String idempotencyHeader;

  final Dio _dio;
  final DateTime Function() _clock;
  Future<FlushResult>? _running;

  /// The current time, from the clock given to the constructor.
  DateTime now() => _clock();

  /// Saves [request] at the end of the queue.
  Future<void> enqueue(QueuedRequest request) => storage.add(request);

  /// Requests waiting to be sent, oldest first.
  Future<List<QueuedRequest>> pending() => storage.pending();

  /// Requests that were given up on.
  Future<List<QueuedRequest>> deadLetters() => storage.deadLetters();

  /// Sends every pending request that is due, oldest first.
  ///
  /// * Success: the request is removed.
  /// * Temporary failure: the request waits [RetryPolicy.delayFor] and stays.
  /// * Permanent failure, or [RetryPolicy.maxAttempts] reached: the request
  ///   becomes a dead letter.
  /// * Server unreachable: the flush stops and the rest wait for next time.
  Future<FlushResult> flush() {
    return _running ??= _flush().whenComplete(() => _running = null);
  }

  Future<FlushResult> _flush() async {
    var sent = 0;
    var retryLater = 0;
    var dead = 0;
    var notDue = 0;

    final items = await storage.pending();
    for (var i = 0; i < items.length; i++) {
      final request = items[i];
      final startedAt = now();
      if (!request.isDue(startedAt)) {
        notDue++;
        continue;
      }

      try {
        await _send(request);
        await storage.remove(request.id);
        sent++;
      } on DioException catch (error) {
        final attempts = request.attempts + 1;
        final message = _describe(error);
        if (policy.isRetryable(error) && attempts < policy.maxAttempts) {
          await storage.update(request.copyWith(
            attempts: attempts,
            nextAttemptAt: startedAt.add(policy.delayFor(attempts)),
            lastError: message,
          ));
          retryLater++;
        } else {
          await storage.update(request.copyWith(
            attempts: attempts,
            lastError: message,
            isDead: true,
          ));
          dead++;
        }
        if (policy.isConnectivityError(error)) {
          final rest = items.skip(i + 1);
          notDue += rest.length;
          return FlushResult(
            sent: sent,
            retryLater: retryLater,
            dead: dead,
            notDue: notDue,
            stoppedOffline: true,
          );
        }
      }
    }

    return FlushResult(
      sent: sent,
      retryLater: retryLater,
      dead: dead,
      notDue: notDue,
    );
  }

  /// Moves a dead letter back into the queue with its attempts reset.
  Future<void> retryDeadLetter(QueuedRequest request) {
    return storage.update(QueuedRequest(
      id: request.id,
      idempotencyKey: request.idempotencyKey,
      method: request.method,
      uri: request.uri,
      headers: request.headers,
      data: request.data,
      createdAt: request.createdAt,
    ));
  }

  Future<void> _send(QueuedRequest request) {
    final headers = <String, Object?>{
      ...request.headers,
      idempotencyHeader: request.idempotencyKey,
    };
    return _dio.requestUri<Object?>(
      Uri.parse(request.uri),
      data: request.data,
      options: Options(
        method: request.method,
        headers: headers,
        extra: {ResilientDioExtra.replay: true},
      ),
    );
  }
}

String _describe(DioException error) {
  final code = error.response?.statusCode;
  final buffer = StringBuffer(error.type.name);
  if (code != null) buffer.write(' $code');
  final message = error.message;
  final cause = error.error;
  if (message != null && message.isNotEmpty) {
    buffer.write(': $message');
  } else if (cause != null) {
    buffer.write(': $cause');
  }
  return buffer.toString();
}
