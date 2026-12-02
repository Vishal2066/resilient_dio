@TestOn('browser')
library;

import 'package:resilient_dio/resilient_dio.dart';
import 'package:resilient_dio/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

QueuedRequest request(String id) => QueuedRequest(
      id: id,
      idempotencyKey: 'key-$id',
      method: 'POST',
      uri: 'https://api.example.com/$id',
      createdAt: DateTime.utc(2026, 12, 1),
    );

void main() {
  setUp(() => web.window.localStorage.clear());

  test('starts empty and survives a reload', () async {
    final first = WebQueueStorage();
    expect(await first.pending(), isEmpty);
    await first.add(request('a'));

    final second = WebQueueStorage();
    expect((await second.pending()).single.id, 'a');
    expect(web.window.localStorage.getItem('resilient_dio.queue'), isNotNull);
  });

  test('two tabs keep both requests', () async {
    final tabA = WebQueueStorage();
    final tabB = WebQueueStorage();
    await tabA.pending();
    await tabB.pending();

    await tabA.add(request('1'));
    await tabB.add(request('2'));

    final ids = (await WebQueueStorage().pending()).map((r) => r.id);
    expect(ids, ['1', '2']);
    expect(tabA.cache, isFalse);
  });

  test('uses its own key', () async {
    final storage = WebQueueStorage(key: 'my-app.queue');
    await storage.add(request('a'));

    expect(storage.key, 'my-app.queue');
    expect(web.window.localStorage.getItem('my-app.queue'), isNotNull);
    expect(web.window.localStorage.getItem('resilient_dio.queue'), isNull);
  });

  test('reports corrupt data and starts empty', () async {
    web.window.localStorage.setItem('resilient_dio.queue', '{broken');
    Object? reported;

    final storage = WebQueueStorage(onCorruptData: (_, e) => reported = e);

    expect(await storage.pending(), isEmpty);
    expect(reported, isA<FormatException>());
  });
}
