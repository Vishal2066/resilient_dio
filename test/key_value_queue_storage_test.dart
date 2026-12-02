import 'dart:convert';

import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

/// A fake key-value store that counts writes.
class FakeStore {
  String? value;
  int writes = 0;

  KeyValueQueueStorage storage({
    void Function(String raw, Object error)? onCorruptData,
    bool cache = true,
  }) {
    return KeyValueQueueStorage(
      read: () async => value,
      write: (v) async {
        writes++;
        value = v;
      },
      onCorruptData: onCorruptData,
      cache: cache,
    );
  }
}

QueuedRequest request(String id) => QueuedRequest(
      id: id,
      idempotencyKey: 'key-$id',
      method: 'POST',
      uri: 'https://api.example.com/$id',
      headers: const {'X-Trace': '1'},
      data: {'id': id},
      createdAt: DateTime.utc(2026, 12, 1),
    );

void main() {
  late FakeStore store;

  setUp(() => store = FakeStore());

  test('starts empty when nothing is saved', () async {
    final storage = store.storage();
    expect(await storage.pending(), isEmpty);
    expect(await storage.deadLetters(), isEmpty);
    expect(store.writes, 0);
  });

  test('survives a restart, keeping order and every field', () async {
    final first = store.storage();
    await first.add(request('a'));
    await first.add(request('b'));
    await first.update(request('b').copyWith(attempts: 2, isDead: true));

    final second = store.storage();
    final pending = await second.pending();
    final dead = await second.deadLetters();

    expect(pending.single.toJson(), request('a').toJson());
    expect(dead.single.attempts, 2);
    expect(dead.single.id, 'b');
  });

  test('saves a versioned JSON document', () async {
    await store.storage().add(request('a'));

    final json = jsonDecode(store.value!) as Map<String, Object?>;
    expect(json['version'], KeyValueQueueStorage.formatVersion);
    expect(json['requests'], hasLength(1));
  });

  test('remove and clear are saved', () async {
    final storage = store.storage();
    await storage.add(request('a'));
    await storage.add(request('b'));
    await storage.remove('a');
    expect((await store.storage().pending()).single.id, 'b');

    await storage.clear();
    expect(await store.storage().pending(), isEmpty);
  });

  test('does not write when nothing changed', () async {
    final storage = store.storage();
    await storage.update(request('ghost'));
    await storage.remove('ghost');
    expect(store.writes, 0);
  });

  test('runs operations one at a time, in call order', () async {
    final storage = store.storage();
    await Future.wait([
      for (var i = 0; i < 20; i++) storage.add(request('r$i')),
    ]);

    final ids = (await store.storage().pending()).map((r) => r.id);
    expect(ids, [for (var i = 0; i < 20; i++) 'r$i']);
  });

  test('a failed write is dropped, reported, and does not block', () async {
    var fail = true;
    final storage = KeyValueQueueStorage(
      read: () async => store.value,
      write: (v) async {
        if (fail) throw StateError('disk full');
        store.value = v;
      },
    );

    await expectLater(storage.add(request('a')), throwsStateError);
    fail = false;
    await storage.add(request('b'));

    expect((await storage.pending()).single.id, 'b');
  });

  test('with cache false, instances keep both requests', () async {
    final a = store.storage(cache: false);
    final b = store.storage(cache: false);
    await a.pending();
    await b.pending();

    await a.add(request('1'));
    await b.add(request('2'));
    await a.remove('missing');

    final ids = (await store.storage().pending()).map((r) => r.id);
    expect(ids, ['1', '2']);
    expect(a.cache, isFalse);
  });

  test('with cache true, the first read is kept', () async {
    final storage = store.storage();
    expect(await storage.pending(), isEmpty);

    await store.storage().add(request('elsewhere'));

    expect(await storage.pending(), isEmpty);
  });

  group('corrupt data', () {
    test('with cache false, reported on each read until the next write',
        () async {
      store.value = 'not json';
      final reported = <String>[];
      final storage = store.storage(
        cache: false,
        onCorruptData: (r, _) => reported.add(r),
      );

      await storage.pending();
      await storage.pending();
      expect(reported, hasLength(2));

      await storage.add(request('a'));
      expect((await storage.pending()).single.id, 'a');
      expect(reported, hasLength(3));
    });

    for (final raw in [
      'not json',
      '{"version": 99, "requests": []}',
      '{"version": 1, "requests": [{"id": 5}]}',
    ]) {
      test('starts empty and reports: $raw', () async {
        store.value = raw;
        final reported = <String>[];

        final storage = store.storage(
          onCorruptData: (r, _) => reported.add(r),
        );

        expect(await storage.pending(), isEmpty);
        expect(reported, [raw]);
        await storage.add(request('a'));
        expect((await store.storage().pending()).single.id, 'a');
      });
    }

    test('an empty string counts as nothing saved', () async {
      store.value = '';
      expect(await store.storage().pending(), isEmpty);
    });
  });
}
