import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

typedef FakeHandler = FutureOr<(int, Object?)> Function(RequestOptions req);

/// Dio adapter that answers from [routes] keyed by "METHOD /path".
/// Records every request so tests can assert on them.
class FakeApi implements HttpClientAdapter {
  FakeApi([Map<String, FakeHandler>? routes]) : routes = routes ?? {};

  final Map<String, FakeHandler> routes;
  final List<RequestOptions> calls = [];

  int count(String key) => calls.where((r) => '${r.method} ${r.path}' == key).length;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    calls.add(options);
    final h = routes['${options.method} ${options.path}'];
    if (h == null) {
      return _json(404, {'error': {'code': 'not_found', 'message': 'no fake for ${options.method} ${options.path}'}});
    }
    final (status, body) = await h(options);
    return _json(status, body);
  }

  ResponseBody _json(int status, Object? body) => ResponseBody.fromString(
        body == null ? '' : jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}

Map<String, Object> envelope(String code, String message, [Map<String, String>? fields]) => {
      'error': {'code': code, 'message': message, 'fields': ?fields},
    };
