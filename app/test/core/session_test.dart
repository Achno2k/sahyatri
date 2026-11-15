import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/auth/session.dart';

import '../support/app_harness.dart';
import '../support/fake_api.dart';

void main() {
  late FakeApi api;
  late ProviderContainer c;

  Future<void> boot(Map<String, String> stored) async {
    FlutterSecureStorage.setMockInitialValues(stored);
    c = ProviderContainer(overrides: [
      apiClientProvider.overrideWith(
        (ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api),
      ),
    ]);
    addTearDown(c.dispose);
    c.listen(sessionProvider, (_, _) {});
    await pumpEventQueue();
  }

  test('a /me response that lands after sign-out does not sign the user back in', () async {
    final gate = Completer<void>();
    api = FakeApi({
      'GET /me': (r) async {
        await gate.future;
        return (200, meJson());
      },
      'POST /auth/logout': (r) => (204, null),
    });
    await boot({});
    await c.read(tokenStoreProvider).save(const Tokens('a1', 'r1'));
    final pending = c.read(sessionProvider.notifier).reloadMe();
    await c.read(sessionProvider.notifier).signOut();
    gate.complete();
    expect(await pending, isNull);
    expect(c.read(sessionProvider), AuthStatus.signedOut);
  });

  test('offline reload after launch keeps the signed-in status', () async {
    var online = true;
    api = FakeApi({'GET /me': (r) => online ? (200, meJson()) : (503, envelope('unavailable', 'down'))});
    await boot({'access_token': 'a1', 'refresh_token': 'r1'});
    expect(c.read(sessionProvider), AuthStatus.signedIn);
    online = false;
    expect(await c.read(sessionProvider.notifier).reloadMe(), isNull);
    expect(c.read(sessionProvider), AuthStatus.signedIn);
  });
}
