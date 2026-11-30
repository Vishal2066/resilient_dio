import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

import 'support/fake_adapter.dart';

void main() {
  late FakeAdapter adapter;
  late MemoryQueueStorage storage;
  late RequestQueue queue;
  late Dio dio;

  setUp(() {
    adapter = FakeAdapter();
    storage = MemoryQueueStorage();
    dio = fakeDio(adapter);
    queue = RequestQueue(storage: storage, dio: dio, clock: FakeClock().call);
    dio.interceptors.add(
      OfflineQueueInterceptor(queue, idGenerator: sequentialIds()),
    );
  });

  Future<DioException> failing(Future<Object?> call) async {
    try {
      await call;
    } on DioException catch (e) {
      return e;
    }
    fail('Expected a DioException');
  }

  test('adds an idempotency key to writes', () async {
    await dio.post<Object?>('/orders', data: {'item': 'tea'});

    expect(adapter.requests.single.headers['Idempotency-Key'], 'id-1');
  });

  test('keeps an idempotency key the caller set', () async {
    await dio.post<Object?>(
      '/orders',
      options: Options(headers: {'Idempotency-Key': 'mine'}),
    );

    expect(adapter.requests.single.headers['Idempotency-Key'], 'mine');
  });

  test('leaves reads alone', () async {
    await dio.get<Object?>('/orders');

    expect(adapter.requests.single.headers['Idempotency-Key'], isNull);
  });

  test('queues a write that fails offline', () async {
    adapter.script.add(offline());

    final e = await failing(dio.post('/orders', data: {'item': 'tea'}));

    expect(e.isQueued, isTrue);
    expect(e.type, DioExceptionType.connectionError);
    expect(e.error, isA<RequestQueuedException>());
    expect(e.error.toString(), contains('was queued'));

    final stored = (await queue.pending()).single;
    expect(stored, same(e.queuedRequest));
    expect(stored.id, 'id-2');
    expect(stored.idempotencyKey, 'id-1');
    expect(stored.uri, 'https://api.example.com/orders');
    expect(stored.data, {'item': 'tea'});
  });

  test('queues a write that gets a temporary server error', () async {
    adapter.script.add(status(503));

    final e = await failing(dio.put('/orders/1', data: {'qty': 2}));

    expect(e.isQueued, isTrue);
    expect(e.response?.statusCode, 503);
    expect(await queue.pending(), hasLength(1));
  });

  test('passes reads through when offline', () async {
    adapter.script.add(offline());

    final e = await failing(dio.get('/orders'));

    expect(e.isQueued, isFalse);
    expect(e.queuedRequest, isNull);
    expect(await queue.pending(), isEmpty);
  });

  test('passes permanent failures through', () async {
    adapter.script.add(status(400));

    final e = await failing(dio.post('/orders', data: {'item': 'tea'}));

    expect(e.isQueued, isFalse);
    expect(e.response?.statusCode, 400);
    expect(await queue.pending(), isEmpty);
  });

  test('respects skipQueue', () async {
    adapter.script.add(offline());

    final e = await failing(
      dio.post(
        '/orders',
        options: Options(extra: {ResilientDioExtra.skipQueue: true}),
      ),
    );

    expect(e.isQueued, isFalse);
    expect(await queue.pending(), isEmpty);
    expect(adapter.requests.single.headers['Idempotency-Key'], isNull);
  });

  test('passes bodies that cannot be stored through', () async {
    adapter.script.add(offline());

    final e = await failing(
      dio.post('/upload', data: FormData.fromMap({'a': '1'})),
    );

    expect(e.isQueued, isFalse);
    expect(await queue.pending(), isEmpty);
  });

  test('passes the original error through if storage fails', () async {
    final broken = RequestQueue(
      storage: _BrokenStorage(),
      dio: dio,
    );
    dio.interceptors
      ..clear()
      ..add(OfflineQueueInterceptor(broken));
    adapter.script.add(offline());

    final e = await failing(dio.post('/orders', data: {'item': 'tea'}));

    expect(e.isQueued, isFalse);
    expect(e.type, DioExceptionType.connectionError);
  });

  test('replays are not queued twice', () async {
    adapter.script.add(offline());
    await failing(dio.post('/orders', data: {'item': 'tea'}));

    adapter.script.add(offline());
    final result = await queue.flush();

    expect(result.stoppedOffline, isTrue);
    final pending = await queue.pending();
    expect(pending, hasLength(1));
    expect(pending.single.attempts, 1);

    final replay = adapter.requests.last;
    expect(replay.headers['Idempotency-Key'], 'id-1');
  });

  test('end to end: offline write is delivered once back online', () async {
    adapter.script.add(offline());
    await failing(dio.post('/orders', data: {'item': 'tea'}));

    final result = await queue.flush();

    expect(result.sent, 1);
    expect(await queue.pending(), isEmpty);
    expect(adapter.requests, hasLength(2));
    expect(
      adapter.requests.map((r) => r.headers['Idempotency-Key']).toSet(),
      {'id-1'},
    );
  });
}

class _BrokenStorage extends MemoryQueueStorage {
  @override
  Future<void> add(QueuedRequest request) async {
    throw StateError('disk full');
  }
}
