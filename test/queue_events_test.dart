import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

import 'support/fake_adapter.dart';

void main() {
  late FakeAdapter adapter;
  late FakeClock clock;
  late RequestQueue queue;
  late List<QueueEvent> events;
  late List<QueueStatus> statuses;

  QueuedRequest request(String id) => QueuedRequest(
        id: id,
        idempotencyKey: 'key-$id',
        method: 'POST',
        uri: 'https://api.example.com/orders/$id',
        createdAt: clock.now,
      );

  setUp(() {
    adapter = FakeAdapter();
    clock = FakeClock();
    queue = RequestQueue(
      storage: MemoryQueueStorage(),
      dio: fakeDio(adapter),
      policy: const RetryPolicy(maxAttempts: 2, jitter: 0),
      clock: clock.call,
    );
    events = [];
    statuses = [];
    queue.events.listen(events.add);
    queue.status.listen(statuses.add);
  });

  tearDown(() => queue.dispose());

  test('enqueue reports the request and the new count', () async {
    await queue.enqueue(request('a'));
    await pumpEventQueue();

    expect(events.single, isA<RequestQueued>());
    expect((events.single as RequestQueued).request.id, 'a');
    expect(statuses.last, const QueueStatus(pending: 1));
  });

  test('a successful flush reports start, delivery and finish', () async {
    await queue.enqueue(request('a'));
    await pumpEventQueue();
    events.clear();

    await queue.flush();
    await pumpEventQueue();

    expect(events, [
      isA<FlushStarted>(),
      isA<RequestDelivered>(),
      isA<FlushFinished>(),
    ]);
    expect((events.last as FlushFinished).result.sent, 1);
    expect(statuses.last, const QueueStatus());
    expect(statuses.last.isEmpty, isTrue);
  });

  test('reports retries, dead letters and revivals', () async {
    adapter.fallback = status(503);
    await queue.enqueue(request('a'));
    await queue.flush();
    clock.advance(const Duration(seconds: 2));
    await queue.flush();
    final dead = (await queue.deadLetters()).single;
    await queue.retryDeadLetter(dead);
    await pumpEventQueue();

    final steps = events
        .where((e) => e is! FlushStarted && e is! FlushFinished)
        .map((e) => e.runtimeType)
        .toList();
    expect(steps, [
      RequestQueued,
      RequestRetryScheduled,
      RequestDeadLettered,
      DeadLetterRevived,
    ]);
    final retry = events.whereType<RequestRetryScheduled>().single;
    expect(retry.request.attempts, 1);
    expect(retry.request.nextAttemptAt, isNotNull);
    final deadEvent = events.whereType<RequestDeadLettered>().single;
    expect(deadEvent.request.isDead, isTrue);
    expect(statuses.last, const QueueStatus(pending: 1));
  });

  test('quick changes are combined into one status update', () async {
    await queue.enqueue(request('a'));
    await queue.enqueue(request('b'));
    await queue.clear();
    await pumpEventQueue();

    expect(statuses.last, const QueueStatus());
    expect(statuses.length, lessThan(3));
  });

  test('isFlushing is true only while a flush runs', () async {
    await queue.enqueue(request('a'));

    final running = queue.flush();
    expect(queue.isFlushing, isTrue);
    await running;

    expect(queue.isFlushing, isFalse);
    expect((await queue.currentStatus()).isFlushing, isFalse);
  });

  test('status only reports changes', () async {
    await queue.enqueue(request('a'));
    await pumpEventQueue();
    await queue.clear();
    await pumpEventQueue();
    await queue.clear();
    await pumpEventQueue();

    expect(statuses, [
      const QueueStatus(pending: 1),
      const QueueStatus(),
    ]);
  });

  test('dispose closes both streams', () async {
    final fresh = RequestQueue(
      storage: MemoryQueueStorage(),
      dio: fakeDio(adapter),
    );
    final eventsDone = expectLater(fresh.events, emitsDone);
    final statusDone = expectLater(fresh.status, emitsDone);

    await fresh.dispose();
    await fresh.enqueue(request('a'));

    await eventsDone;
    await statusDone;
  });

  test('status reports storage errors', () async {
    final broken = RequestQueue(
      storage: _UnreadableStorage(),
      dio: fakeDio(adapter),
    );
    final error = expectLater(broken.status, emitsError(isStateError));

    await broken.enqueue(request('a'));

    await error;
    await broken.dispose();
  });

  test('a flush that throws ends with FlushFailed', () async {
    final broken = RequestQueue(
      storage: _UnreadableStorage(),
      dio: fakeDio(adapter),
    );
    final seen = <QueueEvent>[];
    broken.events.listen(seen.add);

    await expectLater(broken.flush(), throwsStateError);
    await pumpEventQueue();

    expect(seen, [isA<FlushStarted>(), isA<FlushFailed>()]);
    expect((seen.last as FlushFailed).error, isStateError);
    expect(broken.isFlushing, isFalse);
    await broken.dispose();
  });

  test('watchStatus starts with the current counts, then changes', () async {
    await queue.enqueue(request('a'));
    await pumpEventQueue();
    final values = <QueueStatus>[];

    final subscription = queue.watchStatus().listen(values.add);
    await pumpEventQueue();
    expect(values, [const QueueStatus(pending: 1)]);

    await queue.enqueue(request('b'));
    await pumpEventQueue();
    expect(values.last, const QueueStatus(pending: 2));
    await subscription.cancel();
  });

  test('watchStatus passes storage errors and ends with the queue', () async {
    final broken = RequestQueue(
      storage: _UnreadableStorage(),
      dio: fakeDio(adapter),
    );

    final watched = expectLater(
      broken.watchStatus(),
      emitsInOrder([emitsError(isStateError), emitsDone]),
    );
    await pumpEventQueue();
    await broken.dispose();

    await watched;
  });

  test('QueueStatus equality, hashCode and toString', () {
    const a = QueueStatus(pending: 2, dead: 1, isFlushing: true);
    const b = QueueStatus(pending: 2, dead: 1, isFlushing: true);

    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a.isEmpty, isFalse);
    expect(a, isNot(const QueueStatus(pending: 2, dead: 1)));
    expect(a.toString(), contains('pending: 2'));
  });
}

class _UnreadableStorage extends MemoryQueueStorage {
  @override
  Future<List<QueuedRequest>> pending() async {
    throw StateError('unreadable');
  }
}
