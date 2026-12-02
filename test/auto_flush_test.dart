// VM only: in dart2js builds Dio completes responses on the browser's own
// event loop, which fake_async can't drive, so fake-time tests would hang
// after the first send. AutoFlush has no platform-specific code; the rest of
// the suite (including the queue and storage) runs in Chrome too.
@TestOn('vm')
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

import 'support/fake_adapter.dart';

final DateTime start = DateTime.utc(2026, 12, 1, 9);

typedef QueueBody = void Function(
  FakeAsync async,
  RequestQueue queue,
  FakeAdapter adapter,
);

/// Runs [body] in fake time with a queue whose clock follows that time.
void withQueue(
  QueueBody body, {
  RetryPolicy policy = const RetryPolicy(jitter: 0),
  QueueStorage? storage,
  bool preserveOrder = true,
}) {
  fakeAsync((async) {
    final adapter = FakeAdapter();
    final queue = RequestQueue(
      storage: storage ?? MemoryQueueStorage(),
      dio: fakeDio(adapter),
      policy: policy,
      preserveOrder: preserveOrder,
      clock: () => start.add(async.elapsed),
    );
    body(async, queue, adapter);
  });
}

/// Lets futures, microtasks and zero-length timers finish.
void settle(FakeAsync async) {
  for (var i = 0; i < 10; i++) {
    async.elapse(Duration.zero);
    async.flushMicrotasks();
  }
}

QueuedRequest request(String id, DateTime createdAt) => QueuedRequest(
      id: id,
      idempotencyKey: 'key-$id',
      method: 'POST',
      uri: 'https://api.example.com/orders/$id',
      createdAt: createdAt,
    );

List<QueuedRequest> pendingNow(FakeAsync async, RequestQueue queue) {
  late List<QueuedRequest> result;
  unawaited(queue.pending().then((p) => result = p));
  settle(async);
  return result;
}

void main() {
  test('flushes on start', () {
    withQueue((async, queue, adapter) {
      unawaited(queue.enqueue(request('a', start)));
      settle(async);

      AutoFlush(queue).start();
      settle(async);

      expect(adapter.requests, hasLength(1));
      expect(pendingNow(async, queue), isEmpty);
    });
  });

  test('flushes every interval', () {
    withQueue(
      (async, queue, adapter) {
        final auto = AutoFlush(
          queue,
          interval: const Duration(minutes: 1),
          flushOnStart: false,
        )..start();
        unawaited(queue.enqueue(request('a', start)));
        settle(async);

        async.elapse(const Duration(seconds: 59));
        expect(adapter.requests, isEmpty);

        async.elapse(const Duration(seconds: 1));
        settle(async);
        expect(adapter.requests, hasLength(1));
        unawaited(auto.stop());
      },
      policy: const RetryPolicy(jitter: 0, baseDelay: Duration(hours: 1)),
    );
  });

  test('flushes when a trigger fires', () {
    withQueue((async, queue, adapter) {
      final backOnline = StreamController<Object?>();
      AutoFlush(
        queue,
        interval: null,
        triggers: backOnline.stream,
        flushOnStart: false,
      ).start();
      unawaited(queue.enqueue(request('a', start)));
      settle(async);
      expect(adapter.requests, isEmpty);

      backOnline.add(null);
      settle(async);

      expect(adapter.requests, hasLength(1));
    });
  });

  test('a newly queued request is sent baseDelay later', () {
    withQueue((async, queue, adapter) {
      AutoFlush(queue, interval: null, flushOnStart: false).start();
      settle(async);
      unawaited(queue.enqueue(request('a', start)));
      settle(async);

      async.elapse(const Duration(milliseconds: 1999));
      expect(adapter.requests, isEmpty);

      async.elapse(const Duration(milliseconds: 1));
      settle(async);
      expect(adapter.requests, hasLength(1));
    });
  });

  test('wakes up when the retry delay ends', () {
    withQueue((async, queue, adapter) {
      adapter.script.add(status(503));
      unawaited(queue.enqueue(request('a', start)));
      settle(async);

      AutoFlush(queue, interval: null).start();
      settle(async);
      expect(adapter.requests, hasLength(1));

      async.elapse(const Duration(milliseconds: 1900));
      expect(adapter.requests, hasLength(1));

      async.elapse(const Duration(milliseconds: 100));
      settle(async);
      expect(adapter.requests, hasLength(2));
      expect(pendingNow(async, queue), isEmpty);
    });
  });

  test('without preserveOrder, wakes for the earliest request', () {
    withQueue(
      (async, queue, adapter) {
        unawaited(
          queue.enqueue(
            request('later', start).copyWith(
              attempts: 1,
              nextAttemptAt: start.add(const Duration(seconds: 10)),
            ),
          ),
        );
        unawaited(
          queue.enqueue(
            request('early', start).copyWith(
              attempts: 1,
              nextAttemptAt: start.add(const Duration(milliseconds: 500)),
            ),
          ),
        );
        settle(async);
        AutoFlush(queue, interval: null, flushOnStart: false).start();
        settle(async);

        async.elapse(const Duration(milliseconds: 500));
        settle(async);
        expect(adapter.requests.single.uri.path, '/orders/early');
      },
      preserveOrder: false,
    );
  });

  test('stop cancels everything; start is idempotent', () {
    withQueue((async, queue, adapter) {
      final auto = AutoFlush(queue, flushOnStart: false)
        ..start()
        ..start();
      expect(auto.isRunning, isTrue);
      unawaited(auto.stop());
      settle(async);
      expect(auto.isRunning, isFalse);

      unawaited(queue.enqueue(request('a', start)));
      async.elapse(const Duration(minutes: 10));
      expect(adapter.requests, isEmpty);

      FlushResult? result = const FlushResult();
      unawaited(auto.flushNow().then((r) => result = r));
      settle(async);
      expect(result, isNull);
    });
  });

  test('without preserveOrder, offline does not flush back to back', () {
    withQueue(
      (async, queue, adapter) {
        adapter.fallback = offline();
        final created = start.subtract(const Duration(minutes: 1));
        for (final id in ['a', 'b', 'c']) {
          unawaited(queue.enqueue(request(id, created)));
        }
        settle(async);

        AutoFlush(queue, interval: null).start();
        settle(async);
        async.elapse(const Duration(seconds: 1));
        settle(async);

        expect(adapter.requests, hasLength(1));
      },
      preserveOrder: false,
    );
  });

  test('keeps waking up after a failed flush', () {
    final storage = _FlakyStorage();
    withQueue(
      (async, queue, adapter) {
        unawaited(queue.enqueue(request('a', start)));
        settle(async);
        storage.failNext = 1;
        final errors = <Object>[];

        AutoFlush(queue, interval: null, onError: (e, _) => errors.add(e))
            .start();
        settle(async);
        expect(errors, hasLength(1));
        expect(adapter.requests, isEmpty);

        async.elapse(const Duration(seconds: 2));
        settle(async);
        expect(adapter.requests, hasLength(1));
      },
      storage: storage,
    );
  });

  test('stops when the queue is disposed', () {
    withQueue((async, queue, adapter) {
      final auto = AutoFlush(queue, flushOnStart: false)..start();
      unawaited(queue.dispose());
      settle(async);

      expect(auto.isRunning, isFalse);
    });
  });

  test('reports flush errors to onError', () {
    withQueue(
      (async, queue, adapter) {
        final errors = <Object>[];
        AutoFlush(queue, interval: null, onError: (e, _) => errors.add(e))
            .start();
        settle(async);

        expect(errors, isNotEmpty);
        expect(errors.first, isStateError);
      },
      storage: _UnreadableStorage(),
    );
  });

  test('errors are ignored without onError', () {
    withQueue(
      (async, queue, adapter) {
        AutoFlush(queue, interval: null).start();
        settle(async);
      },
      storage: _UnreadableStorage(),
    );
  });
}

class _UnreadableStorage extends MemoryQueueStorage {
  @override
  Future<List<QueuedRequest>> pending() async {
    throw StateError('unreadable');
  }
}

class _FlakyStorage extends MemoryQueueStorage {
  int failNext = 0;

  @override
  Future<List<QueuedRequest>> pending() async {
    if (failNext > 0) {
      failNext--;
      throw StateError('flaky');
    }
    return super.pending();
  }
}
