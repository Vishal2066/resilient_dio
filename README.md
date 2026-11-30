# resilient_dio

[![CI](https://github.com/Vishal2066/resilient_dio/actions/workflows/ci.yml/badge.svg)](https://github.com/Vishal2066/resilient_dio/actions/workflows/ci.yml)

Offline request queue for [Dio](https://pub.dev/packages/dio).

When a write (`POST`, `PUT`, `PATCH`, `DELETE`) fails because the device is
offline or the server is briefly unavailable, resilient_dio saves it and sends
it again later. Every attempt carries the same idempotency key, so the server
can drop duplicates.

Pure Dart: works on Android, iOS, web, macOS, Windows and Linux.

> Status: early development (`0.1.0-dev`). The API may change.

## Usage

```dart
final dio = Dio(BaseOptions(baseUrl: 'https://api.example.com'));
final queue = RequestQueue(storage: MemoryQueueStorage(), dio: dio);
dio.interceptors.add(OfflineQueueInterceptor(queue));

try {
  await dio.post('/orders', data: {'item': 'tea'});
} on DioException catch (e) {
  if (e.isQueued) {
    // Saved for later. Show "will sync when online".
  } else {
    rethrow;
  }
}

// When connectivity returns, the app resumes, or on a timer:
final result = await queue.flush();
```

## How it behaves

| Situation | What happens |
| --- | --- |
| Write succeeds | Passes through, with an `Idempotency-Key` header added |
| Write fails offline, times out, or gets 408/429/502/503/504 | Saved to the queue; the caller gets a `DioException` with `isQueued == true` |
| Write fails with any other status (400, 401, 422, 500...) | Passes through, not queued |
| Read (`GET`, `HEAD`) fails | Passes through, not queued |
| Body is `FormData` or a stream | Passes through, not queued |
| `flush()`: replay succeeds | Removed from the queue |
| `flush()`: replay fails temporarily | Waits 2 s, 4 s, 8 s... (up to 5 min) before the next try |
| `flush()`: permanent failure, or 5 attempts used | Moved to `deadLetters()`; `retryDeadLetter()` puts it back |
| `flush()`: server unreachable | Stops early; the rest wait for the next flush |

Skip the queue for one request with
`Options(extra: {ResilientDioExtra.skipQueue: true})`.

Tune retries with `RetryPolicy(maxAttempts: ..., baseDelay: ..., maxDelay: ..., retryStatusCodes: {...})`.

## Storage

`MemoryQueueStorage` keeps the queue in memory only. To survive app restarts,
implement `QueueStorage` with your own database; `QueuedRequest` has
`toJson()` and `fromJson()`.

## Roadmap

- [x] Queue, interceptor, backoff, dead letters, idempotency keys
- [ ] Status stream for Riverpod / Bloc (`pending` count, flush events)
- [ ] Ready-made persistent storage (file / `shared_preferences`, web)
- [ ] Optional response cache for reads
- [ ] Jitter and `Retry-After` support
- [ ] Flutter inspector widget for the queue and dead letters (separate package)

## License

MIT
