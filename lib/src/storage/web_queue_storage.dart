import 'package:web/web.dart' as web;

import 'key_value_queue_storage.dart';

/// Stores the queue in the browser's `localStorage`. For web only.
///
/// `localStorage` is kept per site (origin) and survives page reloads and
/// browser restarts, unless the user clears site data. Browsers allow about
/// 5 MB per site; if that runs out, the write fails and the request is not
/// queued (the caller gets the original network error).
///
/// Every tab of the site shares the same `localStorage`. This storage reads
/// it before every operation instead of keeping its own copy, so tabs don't
/// overwrite each other's queued requests in normal use. Browsers don't
/// lock `localStorage` between a read and a write, so two tabs changing the
/// queue in the same instant could still collide. Two tabs may both send
/// the same request; its idempotency key lets the server drop the
/// duplicate.
///
/// ```dart
/// import 'package:resilient_dio/web.dart';
///
/// final storage = WebQueueStorage();
/// ```
class WebQueueStorage extends KeyValueQueueStorage {
  /// Creates a storage that keeps the queue under [key] in `localStorage`.
  WebQueueStorage({
    this.key = 'resilient_dio.queue',
    super.onCorruptData,
  }) : super(
          read: () async => web.window.localStorage.getItem(key),
          write: (value) async => web.window.localStorage.setItem(key, value),
          cache: false,
        );

  /// The `localStorage` key the queue is saved under.
  final String key;
}
