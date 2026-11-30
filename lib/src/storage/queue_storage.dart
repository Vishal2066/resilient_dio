import '../queued_request.dart';

/// Where queued requests are kept between attempts.
///
/// Implement this to persist the queue (for example with Hive, SQLite or
/// `shared_preferences`). [MemoryQueueStorage] is the built-in version and
/// keeps everything in memory.
abstract interface class QueueStorage {
  /// Saves a new request at the end of the queue.
  Future<void> add(QueuedRequest request);

  /// Requests still waiting to be sent, oldest first.
  Future<List<QueuedRequest>> pending();

  /// Requests that were given up on, oldest first.
  Future<List<QueuedRequest>> deadLetters();

  /// Replaces the stored request that has the same id.
  Future<void> update(QueuedRequest request);

  /// Deletes the request with [id]. Does nothing if it isn't there.
  Future<void> remove(String id);

  /// Deletes every request, pending and dead.
  Future<void> clear();
}
