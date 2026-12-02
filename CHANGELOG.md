## 0.1.0

First release.

**Queue**
- `OfflineQueueInterceptor`: adds an `Idempotency-Key` header to writes and
  queues writes that fail offline, time out, or get 408, 429, 502, 503 or
  504. Callers get a `DioException` with `isQueued == true`.
- `RequestQueue.flush()`: replays queued requests in order (strict by
  default, `preserveOrder`), with a dead-letter list and an early stop when
  the server is unreachable. Only one flush runs at a time. `clear()` stops
  a running flush before its next request (safe on logout). `FlushResult`
  counts `sent`, `retryLater`, `dead`, `notDue` (still waiting) and
  `heldBack` (not reached because the flush stopped early).
- `Authorization` and `Cookie` are not stored with queued requests
  (`excludedHeaders`); `idempotencyHeader: null` turns the header off for web
  APIs whose CORS settings don't allow it.
- `retryDeadLetter` puts a dead letter back in the queue. It checks the
  stored dead letter, so a stale or already-revived copy returns `false`.

**Retries**
- `RetryPolicy`: retryable errors, max attempts, exponential backoff, ±20%
  jitter (still spread out once waits reach `maxDelay`), and `Retry-After`
  support (seconds or HTTP date, up to `maxRetryAfter`).

**Automatic flushing**
- `AutoFlush`: flushes on start, on an interval, on trigger events (e.g.
  back online, app resumed) and when the next request's retry delay ends.
  It doesn't fire flush after flush while offline, keeps its wake-up timer
  after a failed flush, and stops when the queue is disposed.

**UI state**
- `RequestQueue.watchStatus()`: current `QueueStatus` (pending, dead,
  isFlushing) first, then every change, with nothing missed in between.
- `RequestQueue.events` (sealed `QueueEvent` classes; every `FlushStarted`
  ends in `FlushFinished` or `FlushFailed`), `RequestQueue.status`,
  `currentStatus()`, `isFlushing`, `clear()` and `dispose()`.

**Storage**
- `MemoryQueueStorage`, `KeyValueQueueStorage` (any string key-value store,
  e.g. shared_preferences), `FileQueueStorage`
  (`package:resilient_dio/io.dart`, atomic writes) and `WebQueueStorage`
  (`package:resilient_dio/web.dart`, `localStorage`; reads before every
  operation, so several open tabs don't overwrite each other's requests).
  `cache: false` on `KeyValueQueueStorage` and `FileQueueStorage` picks up
  changes from other isolates or processes that write the same store.

Tested on the Dart VM (3.5 and stable) and in Chrome.
