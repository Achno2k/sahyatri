import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/api_exception.dart';
import 'package:sahyatri/core/api/token_store.dart';

import '../support/fake_api.dart';

void main() {
  late FakeApi api;
  late TokenStore store;
  late ApiClient client;
  var expired = 0;

  String? bearer(RequestOptions r) => r.headers['Authorization'] as String?;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    store = TokenStore();
    await store.save(const Tokens('a1', 'r1'));
    api = FakeApi();
    client = ApiClient(baseUrl: 'http://test/v1', tokens: store, adapter: api);
    expired = 0;
    client.onSessionExpired = () => expired++;
  });

  test('attaches the access token', () async {
    api.routes['GET /me'] = (r) => (200, {'id': 'u1'});
    expect(await client.get('/me'), {'id': 'u1'});
    expect(bearer(api.calls.single), 'Bearer a1');
  });

  test('401 refreshes once, saves new tokens, retries', () async {
    api.routes['GET /me'] = (r) => bearer(r) == 'Bearer a2' ? (200, {'id': 'u1'}) : (401, envelope('unauthorized', 'expired'));
    api.routes['POST /auth/refresh'] = (r) {
      expect(r.data, {'refresh_token': 'r1'});
      return (200, {'access_token': 'a2', 'refresh_token': 'r2'});
    };
    expect(await client.get('/me'), {'id': 'u1'});
    expect(api.count('POST /auth/refresh'), 1);
    final t = await TokenStore().read(); // fresh instance: reads secure storage, not the cache
    expect((t!.access, t.refresh), ('a2', 'r2'));
  });

  test('concurrent 401s share a single refresh', () async {
    final gate = Completer<void>();
    api.routes['GET /me'] = (r) => bearer(r) == 'Bearer a2' ? (200, {'ok': 1}) : (401, envelope('unauthorized', 'x'));
    api.routes['GET /vehicles'] = (r) => bearer(r) == 'Bearer a2' ? (200, []) : (401, envelope('unauthorized', 'x'));
    api.routes['POST /auth/refresh'] = (r) async {
      await gate.future;
      return (200, {'access_token': 'a2', 'refresh_token': 'r2'});
    };
    final f = Future.wait([client.get('/me'), client.get('/vehicles'), client.get('/me')]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gate.complete();
    await f;
    expect(api.count('POST /auth/refresh'), 1);
  });

  test('a 401 for a token another call already replaced retries without refreshing', () async {
    var first = true;
    api.routes['GET /me'] = (r) async {
      if (first) {
        first = false;
        await store.save(const Tokens('a2', 'r2'), rotation: true); // another request refreshed meanwhile
        return (401, envelope('unauthorized', 'expired'));
      }
      return bearer(r) == 'Bearer a2' ? (200, {'ok': 1}) : (401, envelope('unauthorized', 'x'));
    };
    expect(await client.get('/me'), {'ok': 1});
    expect(api.count('POST /auth/refresh'), 0);
  });

  test('a delayed 401 from a previous login is not replayed under the new login', () async {
    final gate = Completer<void>();
    api.routes['PATCH /me'] = (r) async {
      if (bearer(r) == 'Bearer a1') {
        await gate.future;
        return (401, envelope('unauthorized', 'expired'));
      }
      return (200, {'id': 'other'});
    };
    api.routes['POST /auth/refresh'] = (r) => (200, {'access_token': 'x', 'refresh_token': 'y'});
    final pending = client.patch('/me', data: {'name': 'A'});
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await store.clear();
    await store.save(const Tokens('b1', 'rb1')); // user B signs in
    gate.complete();
    await expectLater(pending, throwsA(isA<ApiError>().having((e) => e.status, 'status', 401)));
    expect(api.count('PATCH /me'), 1);
    expect(api.count('POST /auth/refresh'), 0);
    expect((await store.read())!.access, 'b1');
  });

  test('a refresh that returns after sign-out does not restore tokens', () async {
    final gate = Completer<void>();
    api.routes['GET /me'] = (r) => (401, envelope('unauthorized', 'expired'));
    api.routes['POST /auth/refresh'] = (r) async {
      await gate.future;
      return (200, {'access_token': 'a2', 'refresh_token': 'r2'});
    };
    final pending = client.get('/me');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await store.clear();
    gate.complete();
    await expectLater(pending, throwsA(isA<ApiError>()));
    expect(await store.read(), isNull);
    expect(await TokenStore().read(), isNull);
  });

  test('rejected refresh token clears tokens and signals expiry', () async {
    api.routes['GET /me'] = (r) => (401, envelope('unauthorized', 'expired'));
    api.routes['POST /auth/refresh'] = (r) => (401, envelope('session_revoked', 'Session ended'));
    await expectLater(client.get('/me'), throwsA(isA<ApiError>().having((e) => e.status, 'status', 401)));
    expect(expired, 1);
    expect(await TokenStore().read(), isNull);
  });

  test('refresh failing offline keeps tokens and throws NetworkError', () async {
    api.routes['GET /me'] = (r) => (401, envelope('unauthorized', 'expired'));
    api.routes['POST /auth/refresh'] = (r) => throw DioException.connectionError(requestOptions: r, reason: 'offline');
    await expectLater(client.get('/me'), throwsA(isA<NetworkError>()));
    expect(expired, 0);
    expect((await TokenStore().read())!.refresh, 'r1');
  });

  test('retried request that still 401s does not loop', () async {
    api.routes['GET /me'] = (r) => (401, envelope('unauthorized', 'nope'));
    api.routes['POST /auth/refresh'] = (r) => (200, {'access_token': 'a2', 'refresh_token': 'r2'});
    await expectLater(client.get('/me'), throwsA(isA<ApiError>()));
    expect(api.count('GET /me'), 2);
    expect(api.count('POST /auth/refresh'), 1);
  });

  test('auth:false requests send no token and never refresh', () async {
    api.routes['POST /auth/otp/verify'] = (r) => (401, envelope('invalid_code', 'Wrong code'));
    await expectLater(client.post('/auth/otp/verify', data: {}, auth: false), throwsA(isA<ApiError>()));
    expect(bearer(api.calls.single), isNull);
    expect(api.count('POST /auth/refresh'), 0);
  });

  test('error envelope maps to ApiError with fields', () async {
    api.routes['POST /vehicles'] = (r) => (422, envelope('validation', 'Check the form', {'plate': 'required'}));
    await expectLater(
      client.post('/vehicles', data: {}),
      throwsA(isA<ApiError>()
          .having((e) => e.code, 'code', 'validation')
          .having((e) => e.message, 'message', 'Check the form')
          .having((e) => e.fields, 'fields', {'plate': 'Required'})),
    );
  });
}
