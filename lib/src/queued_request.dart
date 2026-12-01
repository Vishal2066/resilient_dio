import 'dart:convert';

import 'package:dio/dio.dart';

/// A request saved for later delivery.
///
/// Only requests whose body can be stored as JSON (a `Map`, `List`,
/// `String`, number, bool or `null`) can be queued. Use
/// [QueuedRequest.tryFromRequestOptions] to build one from Dio options.
class QueuedRequest {
  /// Creates a queued request.
  const QueuedRequest({
    required this.id,
    required this.idempotencyKey,
    required this.method,
    required this.uri,
    required this.createdAt,
    this.headers = const {},
    this.data,
    this.attempts = 0,
    this.nextAttemptAt,
    this.lastError,
    this.isDead = false,
  });

  /// Builds a queued request from Dio [options].
  ///
  /// Returns `null` when the body can't be stored as JSON, for example
  /// `FormData` or a stream.
  ///
  /// Headers named in [excludeHeaders] (any case) are left out, as is
  /// `content-length`.
  static QueuedRequest? tryFromRequestOptions(
    RequestOptions options, {
    required String id,
    required String idempotencyKey,
    required DateTime createdAt,
    Set<String> excludeHeaders = const {},
  }) {
    final data = options.data;
    if (!_isJsonEncodable(data)) return null;

    final skip = {
      Headers.contentLengthHeader,
      for (final name in excludeHeaders) name.toLowerCase(),
    };
    final headers = <String, String>{};
    options.headers.forEach((key, value) {
      if (value == null || skip.contains(key.toLowerCase())) return;
      headers[key] = value.toString();
    });

    return QueuedRequest(
      id: id,
      idempotencyKey: idempotencyKey,
      method: options.method.toUpperCase(),
      uri: options.uri.toString(),
      headers: headers,
      data: data,
      createdAt: createdAt,
    );
  }

  /// Restores a queued request saved with [toJson].
  factory QueuedRequest.fromJson(Map<String, Object?> json) {
    final nextAttemptAt = json['nextAttemptAt'] as String?;
    return QueuedRequest(
      id: json['id']! as String,
      idempotencyKey: json['idempotencyKey']! as String,
      method: json['method']! as String,
      uri: json['uri']! as String,
      headers: (json['headers'] as Map<String, Object?>? ?? const {}).map(
        (key, value) => MapEntry(key, value! as String),
      ),
      data: json['data'],
      createdAt: DateTime.parse(json['createdAt']! as String),
      attempts: json['attempts'] as int? ?? 0,
      nextAttemptAt:
          nextAttemptAt == null ? null : DateTime.parse(nextAttemptAt),
      lastError: json['lastError'] as String?,
      isDead: json['isDead'] as bool? ?? false,
    );
  }

  /// Unique id of this queue entry.
  final String id;

  /// Sent with every attempt so the server can drop duplicates.
  final String idempotencyKey;

  /// HTTP method in upper case, for example `POST`.
  final String method;

  /// Full request URI, including base URL and query parameters.
  final String uri;

  /// Request headers, without `content-length` or excluded headers.
  final Map<String, String> headers;

  /// JSON-encodable request body.
  final Object? data;

  /// When the request was first queued.
  final DateTime createdAt;

  /// How many times the queue has tried to send this request.
  final int attempts;

  /// The earliest time the next attempt may run. `null` means now.
  final DateTime? nextAttemptAt;

  /// Short description of the last failure, if any.
  final String? lastError;

  /// `true` once the request has been given up on (dead letter).
  final bool isDead;

  /// Whether this request may be sent at [now].
  bool isDue(DateTime now) =>
      !isDead && (nextAttemptAt == null || !nextAttemptAt!.isAfter(now));

  /// Returns a copy with the given fields replaced.
  QueuedRequest copyWith({
    int? attempts,
    DateTime? nextAttemptAt,
    String? lastError,
    bool? isDead,
  }) {
    return QueuedRequest(
      id: id,
      idempotencyKey: idempotencyKey,
      method: method,
      uri: uri,
      headers: headers,
      data: data,
      createdAt: createdAt,
      attempts: attempts ?? this.attempts,
      nextAttemptAt: nextAttemptAt ?? this.nextAttemptAt,
      lastError: lastError ?? this.lastError,
      isDead: isDead ?? this.isDead,
    );
  }

  /// Converts this request to a JSON-encodable map.
  Map<String, Object?> toJson() => {
        'id': id,
        'idempotencyKey': idempotencyKey,
        'method': method,
        'uri': uri,
        'headers': headers,
        'data': data,
        'createdAt': createdAt.toIso8601String(),
        'attempts': attempts,
        'nextAttemptAt': nextAttemptAt?.toIso8601String(),
        'lastError': lastError,
        'isDead': isDead,
      };

  @override
  String toString() => 'QueuedRequest($method $uri, id: $id, '
      'attempts: $attempts, isDead: $isDead)';
}

bool _isJsonEncodable(Object? data) {
  if (data == null || data is String || data is num || data is bool) {
    return true;
  }
  if (data is! Map && data is! List) return false;
  try {
    jsonEncode(data);
    return true;
  } on Object {
    return false;
  }
}
