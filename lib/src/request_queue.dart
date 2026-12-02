import 'dart:async';

import 'package:dio/dio.dart';

import 'queue_event.dart';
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
    this.heldBack = 0,
    this.stoppedOffline = false,
  });

  /// Requests delivered and removed from the queue.
  final int sent;

  /// Requests that failed again and will be retried after a delay.
  final int retryLater;

  /// Requests moved to the dead-letter list during this flush.
  final int dead;

  /// Requests skipped because their own retry wait has not finished yet.
  final int notDue;

  /// Requests not tried because the flush stopped before reaching them: the
  /// server was unreachable, or (with [RequestQueue.preserveOrder]) an
  /// earlier request is still waiting for its retry. They may well be due.
  final int heldBack;

  /// `true` when the flush stopped early because the server was unreachable.
  final bool stoppedOffline;

  @override
  String toString() => 'FlushResult(sent: $sent, retryLater: $retryLater, '
      'dead: $dead, notDue: $notDue, heldBack: $heldBack, '
      'stoppedOffline: $stoppedOffline)';
}

/// Stores failed requests and sends them again.
///
/// Call [flush] when connectivity returns, when the app resumes, or on a
/// timer. Only one flush runs at a time; calling [flush] during a flush
/// returns the running one.
///
/// Listen to [events] for each step, or [status] for counts to show in the
/// UI. Call [dispose] when the queue is no longer needed.
class RequestQueue {
  /// Creates a queue that sends requests through [dio].
  ///
  /// [clock] is for tests; it defaults to [DateTime.now].
  RequestQueue({
    required this.storage,
    required Dio dio,
    this.policy = const RetryPolicy(),
    this.idempotencyHeader = 'Idempotency-Key',
    this.preserveOrder = true,
    this.excludedHeaders = const {'authorization', 'cookie'},
    DateTime Function()? clock,
  })  : _dio = dio,
        _clock = clock ?? DateTime.now;

  /// Where requests are kept.
  final QueueStorage storage;

  /// Which failures to retry and how long to wait.
  final RetryPolicy policy;

  /// Header that carries [QueuedRequest.idempotencyKey] on every attempt.
  ///
  /// Set to `null` to send no idempotency header at all. Do this on web when
  /// your API's CORS settings don't allow the header: browsers send a
  /// preflight for custom headers, and a rejected preflight looks like a
  /// connection error, so every write would be queued and never delivered.
  final String? idempotencyHeader;

  /// Whether requests must reach the server in the order they were queued.
  ///
  /// When `true` (the default), a flush stops at the first request that is
  /// waiting for its retry delay or fails with a temporary error, so a later
  /// request can never overtake an earlier one. When `false`, the flush skips
  /// such a request and goes on with the next.
  ///
  /// Either way, a request that becomes a dead letter no longer blocks the
  /// ones behind it.
  final bool preserveOrder;

  /// Header names (any case) that are never saved with a queued request.
  ///
  /// Defaults to `authorization` and `cookie`, so tokens are not written to
  /// storage. Replays go through the same Dio instance, so your auth
  /// interceptor adds a fresh token when the request is sent again.
  final Set<String> excludedHeaders;

  final Dio _dio;
  final DateTime Function() _clock;
  Future<FlushResult>? _running;
  int _generation = 0;
  final StreamController<QueueEvent> _events =
      StreamController<QueueEvent>.broadcast();
  final StreamController<QueueStatus> _status =
      StreamController<QueueStatus>.broadcast();
  QueueStatus? _lastStatus;
  Future<void> _statusChain = Future<void>.value();

  /// Every change to the queue, as it happens.
  Stream<QueueEvent> get events => _events.stream;

  /// The queue's counts, sent whenever they change.
  ///
  /// The stream starts with the next change; use [currentStatus] for the
  /// value right now. Changes that happen close together may arrive as one
  /// update with the latest counts.
  Stream<QueueStatus> get status => _status.stream;

  /// The current counts first, then every change: what a UI should listen
  /// to.
  ///
  /// It subscribes to [status] *before* reading the current counts, so no
  /// change can slip in between. If a change arrives before the first read
  /// finishes, the (older) first read is dropped. Each listener gets its own
  /// stream.
  Stream<QueueStatus> watchStatus() {
    late final StreamController<QueueStatus> controller;
    StreamSubscription<QueueStatus>? subscription;
    controller = StreamController<QueueStatus>(
      onListen: () {
        var sawChange = false;
        subscription = status.listen(
          (value) {
            sawChange = true;
            controller.add(value);
          },
          onError: controller.addError,
          onDone: controller.close,
        );
        unawaited(
          currentStatus().then(
            (value) {
              if (!sawChange && !controller.isClosed) controller.add(value);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!controller.isClosed) controller.addError(error, stackTrace);
            },
          ),
        );
      },
      onCancel: () => subscription?.cancel(),
    );
    return controller.stream;
  }

  /// Whether a flush is running.
  bool get isFlushing => _running != null;

  /// The current time, from the clock given to the constructor.
  DateTime now() => _clock();

  /// Reads the counts from storage.
  Future<QueueStatus> currentStatus() async {
    final pending = await storage.pending();
    final dead = await storage.deadLetters();
    return QueueStatus(
      pending: pending.length,
      dead: dead.length,
      isFlushing: isFlushing,
    );
  }

  /// Saves [request] at the end of the queue.
  Future<void> enqueue(QueuedRequest request) async {
    await storage.add(request);
    _emit(RequestQueued(request));
  }

  /// Deletes every queued request and dead letter.
  ///
  /// A flush that is running stops before its next request, so nothing that
  /// was cleared is sent afterwards (a request already on the wire can't be
  /// recalled). Use this on logout.
  Future<void> clear() async {
    _generation++;
    await storage.clear();
    _publishStatus();
  }

  /// Closes [events] and [status]. The queue must not be used afterwards.
  Future<void> dispose() async {
    await _statusChain;
    await Future.wait<void>([_events.close(), _status.close()]);
  }

  /// Requests waiting to be sent, oldest first.
  Future<List<QueuedRequest>> pending() => storage.pending();

  /// Requests that were given up on.
  Future<List<QueuedRequest>> deadLetters() => storage.deadLetters();

  /// Sends pending requests that are due, oldest first.
  ///
  /// * Success: the request is removed.
  /// * Temporary failure: the request waits [RetryPolicy.nextDelay] and stays.
  ///   With [preserveOrder], the flush stops there.
  /// * Permanent failure, or [RetryPolicy.maxAttempts] reached: the request
  ///   becomes a dead letter.
  /// * Server unreachable: the flush stops and the rest wait for next time.
  Future<FlushResult> flush() {
    return _running ??= _runFlush();
  }

  Future<FlushResult> _runFlush() async {
    _emit(const FlushStarted());
    try {
      final result = await _flush();
      _emit(FlushFinished(result));
      return result;
    } on Object catch (error, stackTrace) {
      _emit(FlushFailed(error, stackTrace));
      rethrow;
    } finally {
      _running = null;
      _publishStatus();
    }
  }

  Future<FlushResult> _flush() async {
    var sent = 0;
    var retryLater = 0;
    var dead = 0;
    var notDue = 0;
    var heldBack = 0;
    var stoppedOffline = false;

    final generation = _generation;
    final items = await storage.pending();
    for (var i = 0; i < items.length; i++) {
      if (generation != _generation) break;
      final request = items[i];
      final startedAt = now();
      if (!request.isDue(startedAt)) {
        notDue++;
        if (preserveOrder) {
          heldBack += items.length - i - 1;
          break;
        }
        continue;
      }

      try {
        await _send(request);
        await storage.remove(request.id);
        sent++;
        _emit(RequestDelivered(request));
      } on DioException catch (error) {
        // Cleared while this request was on the wire: forget it.
        if (generation != _generation) break;
        final attempts = request.attempts + 1;
        final message = _describe(error);
        final keep = policy.isRetryable(error) && attempts < policy.maxAttempts;
        if (keep) {
          final updated = request.copyWith(
            attempts: attempts,
            nextAttemptAt: startedAt.add(
              policy.nextDelay(attempts, error: error, now: startedAt),
            ),
            lastError: message,
          );
          await storage.update(updated);
          retryLater++;
          _emit(RequestRetryScheduled(updated));
        } else {
          final updated = request.copyWith(
            attempts: attempts,
            lastError: message,
            isDead: true,
          );
          await storage.update(updated);
          dead++;
          _emit(RequestDeadLettered(updated));
        }

        final offline = policy.isConnectivityError(error);
        if (offline || (keep && preserveOrder)) {
          stoppedOffline = offline;
          heldBack += items.length - i - 1;
          break;
        }
      }
    }

    return FlushResult(
      sent: sent,
      retryLater: retryLater,
      dead: dead,
      notDue: notDue,
      heldBack: heldBack,
      stoppedOffline: stoppedOffline,
    );
  }

  /// Moves a dead letter back into the queue with its attempts reset.
  ///
  /// Looks up the stored dead letter with [request]'s id, so an out-of-date
  /// copy of the request is fine. Returns `false` and changes nothing if no
  /// dead letter with that id is stored (for example, it was already
  /// revived, or the queue was cleared).
  Future<bool> retryDeadLetter(QueuedRequest request) async {
    final stored = (await storage.deadLetters())
        .where((r) => r.id == request.id)
        .firstOrNull;
    if (stored == null) return false;
    final revived = QueuedRequest(
      id: stored.id,
      idempotencyKey: stored.idempotencyKey,
      method: stored.method,
      uri: stored.uri,
      headers: stored.headers,
      data: stored.data,
      createdAt: stored.createdAt,
    );
    await storage.update(revived);
    _emit(DeadLetterRevived(revived));
    return true;
  }

  void _emit(QueueEvent event) {
    if (_events.isClosed) return;
    _events.add(event);
    _publishStatus();
  }

  /// Recomputes the status after the previous recompute finished, so
  /// listeners never see an older count after a newer one.
  void _publishStatus() {
    _statusChain = _statusChain.then((_) async {
      if (_status.isClosed) return;
      try {
        final next = await currentStatus();
        if (next == _lastStatus || _status.isClosed) return;
        _lastStatus = next;
        _status.add(next);
      } on Object catch (error, stackTrace) {
        if (!_status.isClosed) _status.addError(error, stackTrace);
      }
    });
  }

  Future<void> _send(QueuedRequest request) {
    final header = idempotencyHeader;
    final headers = <String, Object?>{
      ...request.headers,
      if (header != null) header: request.idempotencyKey,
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
