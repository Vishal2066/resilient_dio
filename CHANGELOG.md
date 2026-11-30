## 0.1.0-dev.1

- `OfflineQueueInterceptor`: adds an `Idempotency-Key` header to writes and
  queues writes that fail offline or with 408, 429, 502, 503 or 504.
- `RequestQueue.flush()`: replays queued requests oldest first, with
  exponential backoff, a dead-letter list, and an early stop when offline.
- `QueueStorage` interface and `MemoryQueueStorage`.
- `RetryPolicy` for retryable errors, attempts and delays.
