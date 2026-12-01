import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Decides what the fake server does with one request.
typedef Responder = FutureOr<ResponseBody> Function(RequestOptions options);

/// An [HttpClientAdapter] that answers from a script instead of the network.
///
/// Each request takes the next responder from [script]. When the script is
/// empty, [fallback] answers (200 with `{}` by default).
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter({Responder? fallback}) : fallback = fallback ?? ok();

  final List<Responder> script = [];
  final List<RequestOptions> requests = [];
  Responder fallback;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final responder = script.isEmpty ? fallback : script.removeAt(0);
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}

/// Answers with [statusCode] and a JSON body.
Responder ok([int statusCode = 200, String body = '{}']) {
  return (_) => ResponseBody.fromString(
        body,
        statusCode,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
}

/// Fails as if the device had no connection.
Responder offline() {
  return (options) => throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'offline',
      );
}

/// Fails with a receive timeout.
Responder timeout() {
  return (options) => throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
        message: 'timeout',
      );
}

/// Answers with an error [statusCode].
Responder status(int statusCode) => ok(statusCode, '{"error":true}');

/// A Dio client wired to [adapter].
Dio fakeDio(FakeAdapter adapter) {
  return Dio(BaseOptions(baseUrl: 'https://api.example.com'))
    ..httpClientAdapter = adapter;
}

/// A clock tests can move by hand.
class FakeClock {
  FakeClock([DateTime? start]) : now = start ?? DateTime.utc(2026, 12, 1, 9);

  DateTime now;

  void advance(Duration duration) => now = now.add(duration);

  DateTime call() => now;
}

/// Returns `id-1`, `id-2`, ... in order.
String Function() sequentialIds([String prefix = 'id']) {
  var next = 0;
  return () => '$prefix-${++next}';
}
