import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

QueuedRequest request(String id) => QueuedRequest(
      id: id,
      idempotencyKey: 'key-$id',
      method: 'POST',
      uri: 'https://api.example.com/$id',
      createdAt: DateTime.utc(2026, 12, 1),
    );

void main() {
  late MemoryQueueStorage storage;

  setUp(() => storage = MemoryQueueStorage());

  test('keeps requests in the order they were added', () async {
    await storage.add(request('a'));
    await storage.add(request('b'));
    await storage.add(request('c'));

    final ids = (await storage.pending()).map((r) => r.id);
    expect(ids, ['a', 'b', 'c']);
  });

  test('update keeps the position and splits dead letters out', () async {
    await storage.add(request('a'));
    await storage.add(request('b'));
    await storage.update(request('a').copyWith(attempts: 2));
    await storage.update(request('b').copyWith(isDead: true));

    final pending = await storage.pending();
    expect(pending.single.id, 'a');
    expect(pending.single.attempts, 2);
    expect((await storage.deadLetters()).single.id, 'b');
  });

  test('update ignores unknown ids', () async {
    await storage.update(request('ghost'));
    expect(await storage.pending(), isEmpty);
  });

  test('remove and clear', () async {
    await storage.add(request('a'));
    await storage.add(request('b'));
    await storage.remove('a');
    await storage.remove('missing');
    expect((await storage.pending()).single.id, 'b');

    await storage.clear();
    expect(await storage.pending(), isEmpty);
    expect(await storage.deadLetters(), isEmpty);
  });
}
