import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:resilient_dio/resilient_dio.dart';
import 'package:test/test.dart';

void main() {
  final createdAt = DateTime.utc(2026, 12, 1, 9);

  RequestOptions options({Object? data, Map<String, dynamic>? headers}) {
    return RequestOptions(
      baseUrl: 'https://api.example.com',
      path: '/orders',
      method: 'post',
      queryParameters: {'draft': 'false'},
      headers: headers,
      data: data,
    );
  }

  group('tryFromRequestOptions', () {
    test('captures method, full uri, headers and body', () {
      final request = QueuedRequest.tryFromRequestOptions(
        options(
          data: {'item': 'tea', 'qty': 2},
          headers: {'Authorization': 'Bearer x', 'X-Count': 3},
        ),
        id: 'a',
        idempotencyKey: 'k',
        createdAt: createdAt,
      )!;

      expect(request.method, 'POST');
      expect(request.uri, 'https://api.example.com/orders?draft=false');
      expect(request.headers['Authorization'], 'Bearer x');
      expect(request.headers['X-Count'], '3');
      expect(request.data, {'item': 'tea', 'qty': 2});
      expect(request.attempts, 0);
      expect(request.isDead, isFalse);
    });

    test('drops content-length and null headers', () {
      final request = QueuedRequest.tryFromRequestOptions(
        options(
          data: 'hello',
          headers: {'content-length': '5', 'X-Empty': null},
        ),
        id: 'a',
        idempotencyKey: 'k',
        createdAt: createdAt,
      )!;

      expect(request.headers.keys, isNot(contains('content-length')));
      expect(request.headers.keys, isNot(contains('X-Empty')));
    });

    test('drops excluded headers in any case', () {
      final request = QueuedRequest.tryFromRequestOptions(
        options(
          data: 'hello',
          headers: {
            'Authorization': 'Bearer x',
            'COOKIE': 'a=b',
            'X-Trace': '1',
          },
        ),
        id: 'a',
        idempotencyKey: 'k',
        createdAt: createdAt,
        excludeHeaders: {'authorization', 'Cookie'},
      )!;

      expect(request.headers, {'X-Trace': '1'});
    });

    test('accepts null, string, number and list bodies', () {
      for (final data in <Object?>[
        null,
        'text',
        42,
        true,
        [1, 2]
      ]) {
        final request = QueuedRequest.tryFromRequestOptions(
          options(data: data),
          id: 'a',
          idempotencyKey: 'k',
          createdAt: createdAt,
        );
        expect(request, isNotNull, reason: 'data: $data');
      }
    });

    test('returns null for bodies that cannot be stored as JSON', () {
      for (final data in <Object?>[
        FormData.fromMap({'a': 1}),
        Stream<List<int>>.empty(),
        {'when': DateTime(2026)},
      ]) {
        final request = QueuedRequest.tryFromRequestOptions(
          options(data: data),
          id: 'a',
          idempotencyKey: 'k',
          createdAt: createdAt,
        );
        expect(request, isNull, reason: 'data: ${data.runtimeType}');
      }
    });
  });

  test('survives a JSON round trip', () {
    final original = QueuedRequest(
      id: 'a',
      idempotencyKey: 'k',
      method: 'PUT',
      uri: 'https://api.example.com/orders/1',
      headers: const {'Authorization': 'Bearer x'},
      data: const {
        'items': [1, 2],
      },
      createdAt: createdAt,
      attempts: 2,
      nextAttemptAt: createdAt.add(const Duration(seconds: 4)),
      lastError: 'connectionError',
      isDead: true,
    );

    final json = jsonDecode(jsonEncode(original.toJson()));
    final restored = QueuedRequest.fromJson(json as Map<String, Object?>);

    expect(restored.toJson(), original.toJson());
  });

  test('fromJson fills defaults for missing optional fields', () {
    final restored = QueuedRequest.fromJson({
      'id': 'a',
      'idempotencyKey': 'k',
      'method': 'POST',
      'uri': 'https://api.example.com/x',
      'createdAt': createdAt.toIso8601String(),
    });

    expect(restored.headers, isEmpty);
    expect(restored.attempts, 0);
    expect(restored.nextAttemptAt, isNull);
    expect(restored.isDead, isFalse);
  });

  group('isDue', () {
    final base = QueuedRequest(
      id: 'a',
      idempotencyKey: 'k',
      method: 'POST',
      uri: 'https://api.example.com/x',
      createdAt: createdAt,
    );

    test('is due with no wait set', () {
      expect(base.isDue(createdAt), isTrue);
    });

    test('waits until nextAttemptAt', () {
      final waiting = base.copyWith(
        nextAttemptAt: createdAt.add(const Duration(seconds: 10)),
      );
      expect(waiting.isDue(createdAt), isFalse);
      expect(waiting.isDue(createdAt.add(const Duration(seconds: 10))), isTrue);
    });

    test('is never due once dead', () {
      expect(base.copyWith(isDead: true).isDue(createdAt), isFalse);
    });
  });

  test('toString names the method and uri', () {
    final request = QueuedRequest(
      id: 'a',
      idempotencyKey: 'k',
      method: 'POST',
      uri: 'https://api.example.com/x',
      createdAt: createdAt,
    );
    expect(request.toString(), contains('POST https://api.example.com/x'));
  });
}
