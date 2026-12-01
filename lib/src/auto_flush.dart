import 'dart:async';

import 'queue_event.dart';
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

  /// Whether [start] was called and [stop] wasn't.
  bool get isRunning => _eventSubscription != null;

  /// Starts flushing. Does nothing if already running.
  void start() {
    if (isRunning) return;
    _eventSubscription = queue.events.listen(_onEvent);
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
    if (event is RequestQueued ||
        event is DeadLetterRevived ||
        event is FlushFinished) {
      unawaited(_scheduleWakeUp());
    }
  }

  /// Sets one timer for when the next request becomes due.
  ///
  /// A request that was never tried is due [RetryPolicy.baseDelay] after it
  /// was queued. With [RequestQueue.preserveOrder] only the first request
  /// counts, because the ones behind it can't be sent before it.
  Future<void> _scheduleWakeUp() async {
    try {
      final pending = await queue.pending();
      if (!isRunning) return;
      _wakeUp?.cancel();
      _wakeUp = null;
      if (pending.isEmpty) return;

      final candidates = queue.preserveOrder ? pending.take(1) : pending;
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
