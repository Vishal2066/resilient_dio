import 'queued_request.dart';
import 'request_queue.dart';

/// Something that happened in a [RequestQueue].
///
/// Listen with [RequestQueue.events]. The classes are `final` subclasses of
/// a `sealed` class, so a `switch` over them is checked for completeness.
sealed class QueueEvent {
  const QueueEvent();
}

/// A request was saved to the queue.
final class RequestQueued extends QueueEvent {
  /// Creates the event.
  const RequestQueued(this.request);

  /// The saved request.
  final QueuedRequest request;
}

/// A flush began.
final class FlushStarted extends QueueEvent {
  /// Creates the event.
  const FlushStarted();
}

/// A queued request reached the server and was removed.
final class RequestDelivered extends QueueEvent {
  /// Creates the event.
  const RequestDelivered(this.request);

  /// The delivered request, as it was before sending.
  final QueuedRequest request;
}

/// A replay failed temporarily; the request will be tried again later.
final class RequestRetryScheduled extends QueueEvent {
  /// Creates the event.
  const RequestRetryScheduled(this.request);

  /// The request with its new attempt count and [QueuedRequest.nextAttemptAt].
  final QueuedRequest request;
}

/// A request was given up on and moved to the dead letters.
final class RequestDeadLettered extends QueueEvent {
  /// Creates the event.
  const RequestDeadLettered(this.request);

  /// The dead letter, with [QueuedRequest.lastError] set.
  final QueuedRequest request;
}

/// A dead letter was put back into the queue.
final class DeadLetterRevived extends QueueEvent {
  /// Creates the event.
  const DeadLetterRevived(this.request);

  /// The revived request, with its attempts reset.
  final QueuedRequest request;
}

/// A flush ended.
final class FlushFinished extends QueueEvent {
  /// Creates the event.
  const FlushFinished(this.result);

  /// What the flush did.
  final FlushResult result;
}

/// A flush stopped with an error, for example because storage couldn't be
/// read. [RequestQueue.flush] also throws it.
///
/// Every [FlushStarted] is followed by exactly one [FlushFinished] or
/// [FlushFailed].
final class FlushFailed extends QueueEvent {
  /// Creates the event.
  const FlushFailed(this.error, this.stackTrace);

  /// What went wrong.
  final Object error;

  /// Where it went wrong.
  final StackTrace stackTrace;
}

/// The queue's state at one moment, for showing in the UI.
///
/// Listen with [RequestQueue.status].
class QueueStatus {
  /// Creates a status.
  const QueueStatus({
    this.pending = 0,
    this.dead = 0,
    this.isFlushing = false,
  });

  /// Requests waiting to be sent.
  final int pending;

  /// Requests that were given up on.
  final int dead;

  /// Whether a flush is running.
  final bool isFlushing;

  /// Whether nothing is waiting and nothing was given up on.
  bool get isEmpty => pending == 0 && dead == 0;

  @override
  bool operator ==(Object other) =>
      other is QueueStatus &&
      other.pending == pending &&
      other.dead == dead &&
      other.isFlushing == isFlushing;

  @override
  int get hashCode => Object.hash(pending, dead, isFlushing);

  @override
  String toString() =>
      'QueueStatus(pending: $pending, dead: $dead, isFlushing: $isFlushing)';
}
