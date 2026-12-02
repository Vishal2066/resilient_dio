import 'dart:convert';

import '../queued_request.dart';
import 'queue_storage.dart';

/// Stores the whole queue as one JSON string in any key-value store.
///
/// Give it a [read] and a [write] function and it works with
/// `shared_preferences`, Hive, secure storage, a file, or anything else
/// that can save a string:
///
/// ```dart
/// final prefs = await SharedPreferences.getInstance();
/// final storage = KeyValueQueueStorage(
///   read: () async => prefs.getString('resilient_dio.queue'),
///   write: (value) => prefs.setString('resilient_dio.queue', value),
/// );
/// ```
///
/// By default the data is read once, on first use, and kept in memory.
/// Every change writes the full queue back; if a write fails, the change is
/// dropped and the error is passed on. Operations run one at a time, in the
/// order they were called. This suits queues of up to a few hundred
/// requests.
///
/// The in-memory copy assumes this instance is the only writer. If other
/// instances can write the same key (another browser tab, another isolate,
/// a second queue), set `cache: false` so every operation reads the store
/// first and picks up changes the others made in between. The store must
/// then return fresh data too (for `shared_preferences`, use
/// `SharedPreferencesAsync`, not the caching `SharedPreferences`).
///
/// `cache: false` does not make read, change and write one atomic step
/// across instances: the lock only orders calls within one instance. Two
/// instances changing the queue at the same moment can still lose a
/// request, so keep one writer where you can, or add your own lock.
class KeyValueQueueStorage implements QueueStorage {
  /// Creates a storage that loads with [read] and saves with [write].
  ///
  /// If the saved string can't be read back (corrupt or from an unknown
  /// format), the queue starts empty and [onCorruptData] is called with
  /// the raw string and the error. The next change overwrites it.
  ///
  /// With [cache] `false`, the store is read at the start of every
  /// operation instead of once, so [onCorruptData] is called on every
  /// read until the next change overwrites the corrupt data.
  KeyValueQueueStorage({
    required Future<String?> Function() read,
    required Future<void> Function(String value) write,
    void Function(String raw, Object error)? onCorruptData,
    this.cache = true,
  })  : _read = read,
        _write = write,
        _onCorruptData = onCorruptData;

  /// Version written into the saved JSON, for future migrations.
  static const formatVersion = 1;

  /// Whether the queue is kept in memory after the first read.
  ///
  /// `false` reads the store before every operation, so changes made by
  /// other instances writing the same key are never overwritten.
  final bool cache;

  final Future<String?> Function() _read;
  final Future<void> Function(String value) _write;
  final void Function(String raw, Object error)? _onCorruptData;

  Map<String, QueuedRequest>? _items;
  Future<void> _lock = Future<void>.value();

  @override
  Future<void> add(QueuedRequest request) => _change((items) {
        items[request.id] = request;
        return true;
      });

  @override
  Future<List<QueuedRequest>> pending() => _locked(() async {
        final items = await _load();
        return items.values.where((r) => !r.isDead).toList(growable: false);
      });

  @override
  Future<List<QueuedRequest>> deadLetters() => _locked(() async {
        final items = await _load();
        return items.values.where((r) => r.isDead).toList(growable: false);
      });

  @override
  Future<void> update(QueuedRequest request) => _change((items) {
        if (!items.containsKey(request.id)) return false;
        items[request.id] = request;
        return true;
      });

  @override
  Future<void> remove(String id) =>
      _change((items) => items.remove(id) != null);

  @override
  Future<void> clear() => _change((items) {
        items.clear();
        return true;
      });

  /// Applies [edit] and saves if it returns `true`.
  Future<void> _change(bool Function(Map<String, QueuedRequest> items) edit) {
    return _locked(() async {
      final items = await _load();
      if (!edit(items)) return;
      try {
        await _write(_encode(items.values));
      } on Object {
        // Memory now differs from what was saved: read it again next time.
        _items = null;
        rethrow;
      }
    });
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _lock.then((_) => action());
    _lock = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Map<String, QueuedRequest>> _load() async {
    final cached = _items;
    if (cache && cached != null) return cached;

    final items = <String, QueuedRequest>{};
    final raw = await _read();
    if (raw != null && raw.isNotEmpty) {
      try {
        for (final request in _decode(raw)) {
          items[request.id] = request;
        }
      } on Object catch (error) {
        items.clear();
        _onCorruptData?.call(raw, error);
      }
    }
    return _items = items;
  }

  static String _encode(Iterable<QueuedRequest> requests) => jsonEncode({
        'version': formatVersion,
        'requests': [for (final r in requests) r.toJson()],
      });

  static List<QueuedRequest> _decode(String raw) {
    final json = jsonDecode(raw) as Map<String, Object?>;
    final version = json['version'];
    if (version != formatVersion) {
      throw FormatException('Unknown queue format version: $version');
    }
    final requests = json['requests']! as List<Object?>;
    return [
      for (final item in requests)
        QueuedRequest.fromJson(item! as Map<String, Object?>),
    ];
  }
}
