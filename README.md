# resilient_dio

[![pub package](https://img.shields.io/pub/v/resilient_dio.svg)](https://pub.dev/packages/resilient_dio)
[![CI](https://github.com/Vishal2066/resilient_dio/actions/workflows/ci.yml/badge.svg)](https://github.com/Vishal2066/resilient_dio/actions/workflows/ci.yml)

Offline request queue for [Dio](https://pub.dev/packages/dio).

When a write (`POST`, `PUT`, `PATCH`, `DELETE`) fails because the device is
offline or the server is briefly unavailable, resilient_dio saves it and sends
it again later. Every attempt carries the same idempotency key, so the server
can drop duplicates.

Pure Dart: works on Android, iOS, web, macOS, Windows and Linux.

> Status: 0.1.0, the first release. The API may still change before 1.0.

## Install

```bash
dart pub add resilient_dio
```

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

### Flushing automatically

`AutoFlush` flushes on start, every `interval` (default 1 minute), whenever
`triggers` fires, and exactly when the next queued request becomes due:

```dart
// With connectivity_plus (any "back online" stream works):
final backOnline = Connectivity()
    .onConnectivityChanged
    .where((results) => !results.contains(ConnectivityResult.none));

final autoFlush = AutoFlush(queue, triggers: backOnline)..start();

// Flutter: also flush when the app comes back to the foreground.
final lifecycle = AppLifecycleListener(onResume: autoFlush.flushNow);

// When done:
await autoFlush.stop();
```

resilient_dio itself has no Flutter or connectivity dependency, so it works
in pure Dart (servers, CLIs) too.

## How it behaves

| Situation | What happens |
| --- | --- |
| Write succeeds | Passes through, with an `Idempotency-Key` header added |
| Write fails offline, times out, or gets 408/429/502/503/504 | Saved to the queue; the caller gets a `DioException` with `isQueued == true` |
| Write fails with any other status (400, 401, 422, 500...) | Passes through, not queued |
| Read (`GET`, `HEAD`) fails | Passes through, not queued |
| Body is `FormData` or a stream | Passes through, not queued |
| `flush()`: replay succeeds | Removed from the queue |
| `flush()`: replay fails temporarily | Waits about 2 s, 4 s, 8 s... (up to 5 min, ±20% random jitter), or longer if the server sends `Retry-After`. The flush stops there, so later requests never overtake it (`preserveOrder: false` to skip ahead instead) |
| `flush()`: permanent failure, or 5 attempts used | Moved to `deadLetters()`; `retryDeadLetter()` puts it back |
| `flush()`: server unreachable | Stops early; the rest wait for the next flush |

Skip the queue for one request with
`Options(extra: {ResilientDioExtra.skipQueue: true})`.

Tune retries with `RetryPolicy(maxAttempts: ..., baseDelay: ..., maxDelay: ..., retryStatusCodes: {...}, jitter: ..., respectRetryAfter: ..., maxRetryAfter: ...)`.

Jitter spreads retries out, so a thousand phones coming back online at once
don't all hit your server in the same second. A `Retry-After` header (seconds
or an HTTP date, common on 429 and 503) is respected up to `maxRetryAfter`
(1 hour), even beyond `maxDelay`.

### Order

Queued requests are replayed in the order they were queued, and with the
default `preserveOrder: true` a request waiting for its retry delay holds back
the ones behind it. A request that becomes a dead letter stops blocking.
`FlushResult.notDue` counts requests whose own retry wait hasn't finished;
`FlushResult.heldBack` counts the ones behind a stop that weren't tried.
New live requests are not held back by the queue: a write sent while older
ones are still queued can reach the server first. If that matters for your
API, call `flush()` before sending, or check `pending()`.

### Auth headers

`Authorization` and `Cookie` are not saved with queued requests
(`excludedHeaders` changes the list). Replays go through the same Dio
instance, so your auth interceptor adds a fresh token when they are sent.

### Web

The `Idempotency-Key` header is a custom header, so browsers send a CORS
preflight for it. If your API doesn't allow it in
`Access-Control-Allow-Headers`, the browser blocks the request, Dio reports a
connection error, and the write is queued but can never be delivered. Either
allow the header on the server, or turn it off with
`RequestQueue(idempotencyHeader: null)` (writes are then not protected from
duplicates).

## Showing queue state in the UI

`queue.watchStatus()` gives the current `QueueStatus` (`pending`, `dead`,
`isFlushing`) first and then every change. It subscribes before reading, so
no change is missed in between. (`queue.status` is the raw change stream,
without the first value.)

`queue.events` sends every step: `RequestQueued`, `FlushStarted`,
`RequestDelivered`, `RequestRetryScheduled`, `RequestDeadLettered`,
`DeadLetterRevived`, and then exactly one of `FlushFinished` or
`FlushFailed`. The events are a sealed class, so a `switch` over them is
checked by the compiler.

Riverpod:

```dart
final queueStatusProvider = StreamProvider<QueueStatus>(
  (ref) => ref.watch(requestQueueProvider).watchStatus(),
);
```

Bloc:

```dart
class QueueStatusCubit extends Cubit<QueueStatus> {
  QueueStatusCubit(RequestQueue queue) : super(const QueueStatus()) {
    _subscription = queue.watchStatus().listen(emit);
  }

  late final StreamSubscription<QueueStatus> _subscription;

  @override
  Future<void> close() async {
    await _subscription.cancel(); // before super.close(): no emit after close
    return super.close();
  }
}
```

Call `queue.clear()` on logout: a flush that is running stops before its next
request, so the previous user's queued writes aren't sent.

Call `queue.dispose()` when the queue is no longer needed.

## Storage

| Storage | Import | Survives restart | Platforms |
| --- | --- | --- | --- |
| `MemoryQueueStorage` | `resilient_dio.dart` | No | All |
| `KeyValueQueueStorage` | `resilient_dio.dart` | Yes | All (you give it `read` / `write`) |
| `FileQueueStorage` | `resilient_dio/io.dart` | Yes | Android, iOS, macOS, Windows, Linux, servers |
| `WebQueueStorage` | `resilient_dio/web.dart` | Yes (until site data is cleared) | Web |

`KeyValueQueueStorage` works with any store that can save a string:

```dart
final prefs = await SharedPreferences.getInstance();
final storage = KeyValueQueueStorage(
  read: () async => prefs.getString('resilient_dio.queue'),
  write: (value) => prefs.setString('resilient_dio.queue', value),
);
```

`FileQueueStorage` writes to a temporary file and then swaps it in, so a
crash mid-write can't corrupt the queue:

```dart
import 'package:resilient_dio/io.dart';

final dir = await getApplicationSupportDirectory(); // path_provider
final storage = FileQueueStorage(File('${dir.path}/resilient_dio.json'));
```

`WebQueueStorage` keeps the queue in the browser's `localStorage`
(about 5 MB per site):

```dart
import 'package:resilient_dio/web.dart';

final storage = WebQueueStorage();
```

Every tab of a site shares `localStorage`, so `WebQueueStorage` reads it
before each operation, so tabs don't overwrite each other's queued requests
in normal use.
Two tabs may both send the same request; the idempotency key lets your server
drop the duplicate.

In a Flutter app that targets web *and* mobile, pick one with a conditional
import. If you use `KeyValueQueueStorage` with shared_preferences on web, use
`SharedPreferencesAsync` with `cache: false`: the classic `SharedPreferences`
keeps its own copy per tab.

`KeyValueQueueStorage` and `FileQueueStorage` keep the queue in memory after
the first read, assuming they are the only writer. If another isolate or
process can write the same key or file, pass `cache: false` so each operation
picks up the others' changes. That isn't a cross-process lock: two writers
changing the queue at the same moment can still lose a request, so keep one
writer per file where you can. All of them save
the whole queue on every change, which suits queues of up to a few hundred
requests. For
something else (SQLite, Isar...), implement `QueueStorage`; `QueuedRequest`
has `toJson()` and `fromJson()`.

## Roadmap

Full plan: [ROADMAP.md](ROADMAP.md).


- [x] Queue, interceptor, backoff, dead letters, idempotency keys
- [x] Status stream for Riverpod / Bloc (`pending` count, flush events)
- [x] Persistent storage: any key-value store, files
- [x] Web storage (`localStorage`), tests run in Chrome in CI
- [ ] Optional response cache for reads
- [x] Jitter and `Retry-After` support
- [ ] Flutter inspector widget for the queue and dead letters (separate package)

## License

MIT
