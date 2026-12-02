import 'dart:async';

import 'queue_event.dart';
import 'queued_request.dart';
import 'request_queue.dart';

/// Flushes a [RequestQueue] by itself, so the app doesn't have to.
///
/// It flushes:
/// * when [start] is called (if [flushOnStart]),
/// * every [interval] (if set),
/// * whenever [triggers] sends an event, for example "back online" from a
///   connectivity package, or "app resumed",
/// * when the next queued request becomes due, so a retry delay of 8 s
///   really is about 8 s and not "whenever the next timer fires".
///
/// ```dart
/// final autoFlush = AutoFlush(queue, triggers: backOnline)..start();
/// // later
/// await autoFlush.stop();
/// ```
class AutoFlush {
  /// Creates an auto-flush helper for [queue]. Call [start] to begin.
  AutoFlush(
    this.queue, {
    this.interval = const Duration(minutes: 1),
    this.triggers,
    this.flushOnStart = true,
    this.onError,
  });

  /// The queue to flush.
  final RequestQueue queue;

  /// Time between regular flushes. `null` turns the regular flush off.
  final Duration? interval;

  /// Each event on this stream starts a flush.
  final Stream<Object?>? triggers;

  /// Whether [start] flushes right away.
  final bool flushOnStart;

  /// Called when a flush fails, for example because storage can't be read.
  /// Errors are ignored when this is `null`.
  final void Function(Object error, StackTrace stackTrace)? onError;

  Timer? _ticker;
  Timer? _wakeUp;
  StreamSubscription<Object?>? _triggerSubscription;
  StreamSubscription<QueueEvent>? _eventSubscription;
  int _wakeUpCalls = 0;

  /// Whether [start] was called and [stop] wasn't.
  bool get isRunning => _eventSubscription != null;

  /// Starts flushing. Does nothing if already running.
  void start() {
    if (isRunning) return;
    _eventSubscription = queue.events.listen(
      _onEvent,
      // The queue was disposed: nothing left to flush.
      onDone: () => unawaited(stop()),
    );
    final every = interval;
    if (every != null) {
      _ticker = Timer.periodic(every, (_) => unawaited(flushNow()));
    }
    _triggerSubscription = triggers?.listen((_) => unawaited(flushNow()));
    if (flushOnStart) {
      unawaited(flushNow());
    } else {
      unawaited(_scheduleWakeUp());
    }
  }

  /// Stops all timers and listeners. [start] can be called again later.
  Future<void> stop() async {
    final triggerSubscription = _triggerSubscription;
    final eventSubscription = _eventSubscription;
    _ticker?.cancel();
    _ticker = null;
    _wakeUp?.cancel();
    _wakeUp = null;
    _triggerSubscription = null;
    _eventSubscription = null;
    await triggerSubscription?.cancel();
    await eventSubscription?.cancel();
  }

  /// Flushes now. Returns `null` if not running or if the flush failed.
  Future<FlushResult?> flushNow() async {
    if (!isRunning) return null;
    try {
      return await queue.flush();
    } on Object catch (error, stackTrace) {
      onError?.call(error, stackTrace);
      return null;
    }
  }

  void _onEvent(QueueEvent event) {
    switch (event) {
      case FlushFinished(:final result):
        unawaited(_scheduleWakeUp(offline: result.stoppedOffline));
      case RequestQueued() || DeadLetterRevived() || FlushFailed():
        unawaited(_scheduleWakeUp());
      case FlushStarted() ||
            RequestDelivered() ||
            RequestRetryScheduled() ||
            RequestDeadLettered():
        break;
    }
  }

  /// Sets one timer for when the next request becomes due.
  ///
  /// A request that was never tried is due [RetryPolicy.baseDelay] after it
  /// was queued. With [RequestQueue.preserveOrder] only the first request
  /// counts, because the ones behind it can't be sent before it.
  ///
  /// After a flush that stopped because the server was unreachable
  /// ([offline]), requests that were never tried are skipped: only requests
  /// with a retry time count. Otherwise their "due" time would already have
  /// passed and each wake-up would try one more request, back to back.
  ///
  /// Only the latest call sets the timer, so an older, slower read of the
  /// queue can't replace a newer one.
  Future<void> _scheduleWakeUp({bool offline = false}) async {
    final call = ++_wakeUpCalls;
    try {
      final pending = await queue.pending();
      if (!isRunning || call != _wakeUpCalls) return;
      _wakeUp?.cancel();
      _wakeUp = null;
      if (pending.isEmpty) return;

      Iterable<QueuedRequest> candidates =
          queue.preserveOrder ? pending.take(1) : pending;
      if (offline) {
        final waiting = candidates.where((r) => r.nextAttemptAt != null);
        if (waiting.isNotEmpty) candidates = waiting;
      }
      DateTime? earliest;
      for (final request in candidates) {
        final at = request.nextAttemptAt ??
            request.createdAt.add(queue.policy.baseDelay);
        if (earliest == null || at.isBefore(earliest)) earliest = at;
      }

      var wait = earliest!.difference(queue.now());
      if (wait.isNegative) wait = Duration.zero;
      _wakeUp = Timer(wait, () {
        _wakeUp = null;
        unawaited(flushNow());
      });
    } on Object catch (error, stackTrace) {
      onError?.call(error, stackTrace);
    }
  }
}
