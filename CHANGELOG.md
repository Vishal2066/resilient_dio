## 0.1.0-dev.1

- `WebQueueStorage` (`package:resilient_dio/web.dart`, `localStorage`). The
  test suite also runs in Chrome in CI.
- `KeyValueQueueStorage` (any string key-value store) and `FileQueueStorage`
  (`package:resilient_dio/io.dart`, atomic writes) for queues that survive
  app restarts.
- `AutoFlush`: flushes on start, on an interval, on trigger events (e.g.
  back online) and when the next request's retry delay ends.
- `RetryPolicy.jitter` (default ±20%) and `Retry-After` support
  (`respectRetryAfter`, `maxRetryAfter`), via `RetryPolicy.nextDelay` and
  `RetryPolicy.retryAfter`.
- `RequestQueue.events` (sealed `QueueEvent` classes) and
  `RequestQueue.status` (`QueueStatus`: pending, dead, isFlushing), plus
  `currentStatus()`, `isFlushing`, `clear()` and `dispose()`.
- `OfflineQueueInterceptor`: adds an `Idempotency-Key` header to writes and
  queues writes that fail offline or with 408, 429, 502, 503 or 504.
- `RequestQueue.flush()`: replays queued requests oldest first, with
  exponential backoff, a dead-letter list, and an early stop when offline.
- `QueueStorage` interface and `MemoryQueueStorage`.
- `RetryPolicy` for retryable errors, attempts and delays.
- Strict replay order by default (`preserveOrder`).
- `Authorization` and `Cookie` are not stored with queued requests
  (`excludedHeaders`).
- `idempotencyHeader: null` turns the header off (for web APIs whose CORS
  settings don't allow it).
- `retryDeadLetter` returns whether the request was revived. It checks the
  stored dead letter, so a stale or already-revived copy returns `false`.
- `FlushResult.heldBack` counts requests the flush didn't reach because it
  stopped early; `notDue` now only counts requests still waiting themselves.
