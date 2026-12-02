@TestOn('vm')
library;

import 'dart:io';

import 'package:resilient_dio/io.dart';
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
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('resilient_dio_test');
    file = File('${dir.path}/nested/folder/queue.json');
  });

  tearDown(() => dir.delete(recursive: true));

  test('starts empty when the file does not exist', () async {
    expect(await FileQueueStorage(file).pending(), isEmpty);
    expect(file.existsSync(), isFalse);
  });

  test('creates the folder and survives a restart', () async {
    final first = FileQueueStorage(file);
    await first.add(request('a'));
    await first.add(request('b'));
    await first.remove('a');

    final second = FileQueueStorage(file);
    expect((await second.pending()).single.id, 'b');
    expect(second.file.path, file.path);
  });

  test('leaves no temporary file behind', () async {
    await FileQueueStorage(file).add(request('a'));

    final names = file.parent.listSync().map((e) => e.uri.pathSegments.last);
    expect(names, ['queue.json']);
  });

  test('reports a corrupt file and starts empty', () async {
    await file.parent.create(recursive: true);
    await file.writeAsString('{broken');
    Object? reported;

    final storage = FileQueueStorage(
      file,
      onCorruptData: (_, error) => reported = error,
    );

    expect(await storage.pending(), isEmpty);
    expect(reported, isA<FormatException>());
  });

  test('with cache false, sees a request added by another instance',
      () async {
    final a = FileQueueStorage(file, cache: false);
    final b = FileQueueStorage(file, cache: false);
    await a.pending();
    await b.pending();

    await a.add(request('1'));
    await b.add(request('2'));

    final ids = (await FileQueueStorage(file).pending()).map((r) => r.id);
    expect(ids, ['1', '2']);
  });
}
