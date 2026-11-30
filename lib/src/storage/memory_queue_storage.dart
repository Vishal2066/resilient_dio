import '../queued_request.dart';
import 'queue_storage.dart';

/// Keeps the queue in memory. Everything is lost when the app stops.
///
/// Useful for tests and for apps that only need to survive short drops in
/// connection while running.
class MemoryQueueStorage implements QueueStorage {
  final Map<String, QueuedRequest> _items = {};

  @override
  Future<void> add(QueuedRequest request) async {
    _items[request.id] = request;
  }

  @override
  Future<List<QueuedRequest>> pending() async =>
      _items.values.where((r) => !r.isDead).toList(growable: false);

  @override
  Future<List<QueuedRequest>> deadLetters() async =>
      _items.values.where((r) => r.isDead).toList(growable: false);

  @override
  Future<void> update(QueuedRequest request) async {
    if (_items.containsKey(request.id)) _items[request.id] = request;
  }

  @override
  Future<void> remove(String id) async {
    _items.remove(id);
  }

  @override
  Future<void> clear() async {
    _items.clear();
  }
}
