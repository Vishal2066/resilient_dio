import 'dart:async';

import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

import 'support/fake_adapter.dart';

void main() {
  late FakeAdapter adapter;
  late FakeClock clock;
  late MemoryQueueStorage storage;
  late RequestQueue queue;

  QueuedRequest request(String id, {int attempts = 0}) => QueuedRequest(
        id: id,
        idempotencyKey: 'key-$id',
        method: 'POST',
        uri: 'https://api.example.com/orders/$id',
        headers: const {'Authorization': 'Bearer x'},
        data: {'id': id},
        createdAt: clock.now,
        attempts: attempts,
      );

  setUp(() {
    adapter = FakeAdapter();
    clock = FakeClock();
    storage = MemoryQueueStorage();
    queue = RequestQueue(
      storage: storage,
      dio: fakeDio(adapter),
      policy: const RetryPolicy(maxAttempts: 3, jitter: 0),
      clock: clock.call,
    );
  });

  test('sends due requests in order and removes them', () async {
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));

    final result = await queue.flush();

    expect(result.sent, 2);
    expect(result.stoppedOffline, isFalse);
    expect(await queue.pending(), isEmpty);
    expect(adapter.requests.map((r) => r.uri.path), [
      '/orders/a',
      '/orders/b',
    ]);
  });

  test('replays method, body, headers, idempotency key and replay flag',
      () async {
    await queue.enqueue(request('a'));
    await queue.flush();

    final sent = adapter.requests.single;
    expect(sent.method, 'POST');
    expect(sent.data, {'id': 'a'});
    expect(sent.headers['Authorization'], 'Bearer x');
    expect(sent.headers['Idempotency-Key'], 'key-a');
    expect(sent.extra[ResilientDioExtra.replay], isTrue);
  });

  test('a temporary failure waits with backoff', () async {
    adapter.script.add(status(503));
    await queue.enqueue(request('a'));

    final result = await queue.flush();

    expect(result.retryLater, 1);
    final stored = (await queue.pending()).single;
    expect(stored.attempts, 1);
    expect(stored.lastError, startsWith('badResponse 503'));
    expect(stored.nextAttemptAt, clock.now.add(const Duration(seconds: 2)));
  });

  test('waits as long as Retry-After asks', () async {
    adapter.script.add(
      (_) => ResponseBody.fromString(
        '{}',
        503,
        headers: {
          'retry-after': ['30'],
        },
      ),
    );
    await queue.enqueue(request('a'));

    await queue.flush();

    final stored = (await queue.pending()).single;
    expect(stored.nextAttemptAt, clock.now.add(const Duration(seconds: 30)));
  });

  test('skips requests whose wait has not finished', () async {
    adapter.script.add(status(503));
    await queue.enqueue(request('a'));
    await queue.flush();

    final early = await queue.flush();
    expect(early.notDue, 1);
    expect(adapter.requests, hasLength(1));

    clock.advance(const Duration(seconds: 2));
    final later = await queue.flush();
    expect(later.sent, 1);
    expect(await queue.pending(), isEmpty);
  });

  test('becomes a dead letter after maxAttempts', () async {
    adapter.fallback = status(503);
    await queue.enqueue(request('a', attempts: 2));

    final result = await queue.flush();

    expect(result.dead, 1);
    expect(await queue.pending(), isEmpty);
    final dead = (await queue.deadLetters()).single;
    expect(dead.attempts, 3);
    expect(dead.isDead, isTrue);
  });

  test('a permanent failure becomes a dead letter at once', () async {
    adapter.script.add(status(422));
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));

    final result = await queue.flush();

    expect(result.dead, 1);
    expect(result.sent, 1);
    expect((await queue.deadLetters()).single.id, 'a');
  });

  test('stops early when the server is unreachable', () async {
    adapter.script.add(offline());
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));
    await queue.enqueue(request('c'));

    final result = await queue.flush();

    expect(result.stoppedOffline, isTrue);
    expect(result.retryLater, 1);
    expect(result.notDue, 0);
    expect(result.heldBack, 2);
    expect(adapter.requests, hasLength(1));
    expect((await queue.pending()).map((r) => r.id), ['a', 'b', 'c']);
  });

  test('timeouts also stop the flush', () async {
    adapter.script.add(timeout());
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));

    final result = await queue.flush();

    expect(result.stoppedOffline, isTrue);
    expect(adapter.requests, hasLength(1));
  });

  test('an unexpected error becomes a dead letter', () async {
    adapter.script.add((_) => throw StateError('boom'));
    await queue.enqueue(request('a'));

    final result = await queue.flush();

    expect(result.dead, 1);
    final dead = (await queue.deadLetters()).single;
    expect(dead.lastError, startsWith('unknown'));
  });

  test('a flush during a flush returns the running one', () async {
    await queue.enqueue(request('a'));

    final first = queue.flush();
    final second = queue.flush();

    expect(identical(first, second), isTrue);
    expect((await first).sent, 1);
    expect(adapter.requests, hasLength(1));

    await queue.enqueue(request('b'));
    expect((await queue.flush()).sent, 1);
  });

  test('retryDeadLetter puts a dead letter back with attempts reset', () async {
    adapter.script.add(status(422));
    await queue.enqueue(request('a'));
    await queue.flush();

    final dead = (await queue.deadLetters()).single;
    expect(await queue.retryDeadLetter(dead), isTrue);

    final revived = (await queue.pending()).single;
    expect(revived.attempts, 0);
    expect(revived.lastError, isNull);
    expect(revived.idempotencyKey, 'key-a');
    expect((await queue.flush()).sent, 1);
  });

  test('keeps order: later requests wait while an earlier one backs off',
      () async {
    adapter.script.add(status(503));
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));
    await queue.enqueue(request('c'));

    final first = await queue.flush();

    expect(first.retryLater, 1);
    expect(first.notDue, 0);
    expect(first.heldBack, 2);
    expect(first.stoppedOffline, isFalse);
    expect(adapter.requests, hasLength(1));

    final early = await queue.flush();
    expect(early.notDue, 1);
    expect(early.heldBack, 2);
    expect(adapter.requests, hasLength(1));

    clock.advance(const Duration(seconds: 2));
    expect((await queue.flush()).sent, 3);
    expect(adapter.requests.map((r) => r.uri.path), [
      '/orders/a',
      '/orders/a',
      '/orders/b',
      '/orders/c',
    ]);
  });

  test('a dead letter does not block the requests behind it', () async {
    adapter.script.add(status(503));
    await queue.enqueue(request('a', attempts: 2));
    await queue.enqueue(request('b'));

    final result = await queue.flush();

    expect(result.dead, 1);
    expect(result.sent, 1);
  });

  test('preserveOrder false: later requests overtake one that backs off',
      () async {
    final unordered = RequestQueue(
      storage: storage,
      dio: fakeDio(adapter),
      preserveOrder: false,
      clock: clock.call,
    );
    adapter.script.add(status(503));
    await unordered.enqueue(request('a'));
    await unordered.enqueue(request('b'));

    final first = await unordered.flush();
    expect(first.retryLater, 1);
    expect(first.sent, 1);

    final second = await unordered.flush();
    expect(second.notDue, 1);
    expect(second.heldBack, 0);
    expect((await unordered.pending()).single.id, 'a');
  });

  test('sends no idempotency header when idempotencyHeader is null', () async {
    final noHeader = RequestQueue(
      storage: storage,
      dio: fakeDio(adapter),
      idempotencyHeader: null,
      clock: clock.call,
    );
    await noHeader.enqueue(
      QueuedRequest(
        id: 'a',
        idempotencyKey: 'key-a',
        method: 'POST',
        uri: 'https://api.example.com/orders/a',
        createdAt: clock.now,
      ),
    );

    await noHeader.flush();

    expect(adapter.requests.single.headers['Idempotency-Key'], isNull);
  });

  test('retryDeadLetter ignores a request that is not dead', () async {
    await queue.enqueue(request('a', attempts: 1));

    final revived = await queue.retryDeadLetter(request('a', attempts: 1));

    expect(revived, isFalse);
    expect((await queue.pending()).single.attempts, 1);
  });

  test('retryDeadLetter is false for a cleared dead letter', () async {
    adapter.script.add(status(422));
    await queue.enqueue(request('a'));
    await queue.flush();
    final dead = (await queue.deadLetters()).single;

    await storage.clear();

    expect(await queue.retryDeadLetter(dead), isFalse);
    expect(await queue.pending(), isEmpty);
  });

  test('retryDeadLetter with a stale copy revives only once', () async {
    adapter.script.add(status(422));
    await queue.enqueue(request('a'));
    await queue.flush();
    final dead = (await queue.deadLetters()).single;

    expect(await queue.retryDeadLetter(dead), isTrue);
    expect(await queue.retryDeadLetter(dead), isFalse);
    expect((await queue.pending()).single.attempts, 0);
  });

  test('clear during a flush stops further sends', () async {
    final release = Completer<void>();
    adapter.script.add((_) async {
      await release.future;
      return ResponseBody.fromString('{}', 200);
    });
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));

    final flushing = queue.flush();
    await pumpEventQueue();
    expect(adapter.requests, hasLength(1));
    await queue.clear();
    release.complete();
    final result = await flushing;

    expect(adapter.requests, hasLength(1));
    expect(result.sent, 1);
    expect(await queue.pending(), isEmpty);
  });

  test('a request cleared while on the wire is not retried', () async {
    final release = Completer<void>();
    adapter.script.add((options) async {
      await release.future;
      return status(503)(options);
    });
    final events = <QueueEvent>[];
    queue.events.listen(events.add);
    await queue.enqueue(request('a'));

    final flushing = queue.flush();
    await pumpEventQueue();
    await queue.clear();
    release.complete();
    final result = await flushing;
    await pumpEventQueue();

    expect(result.retryLater, 0);
    expect(events.whereType<RequestRetryScheduled>(), isEmpty);
    expect(await queue.pending(), isEmpty);
  });

  test('FlushResult.toString lists the counts', () {
    expect(
      const FlushResult(sent: 1, dead: 2, heldBack: 3).toString(),
      allOf(contains('sent: 1'), contains('dead: 2'), contains('heldBack: 3')),
    );
  });
}
