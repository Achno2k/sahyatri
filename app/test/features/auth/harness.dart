import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/features/auth/data/social_auth.dart';
import 'package:sahyatri/main.dart';

import '../../support/fake_api.dart';

/// test/support/app_harness.dart's pumpApp plus a fake social provider.
Future<ProviderContainer> pumpAuthApp(WidgetTester tester, FakeApi api, {Tokens? tokens, SocialAuth? social}) async {
  FlutterSecureStorage.setMockInitialValues(
    tokens == null ? {} : {'access_token': tokens.access, 'refresh_token': tokens.refresh},
  );
  final container = ProviderContainer(overrides: [
    apiClientProvider.overrideWith(
      (ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api),
    ),
    if (social != null) socialAuthProvider.overrideWithValue(social),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  return container;
}

/// Full Me body as the spec defines it.
Map<String, Object?> me({bool onboarded = false, bool phone = true, String name = '', String? gender}) => {
      'id': 'u1',
      'phone': phone ? '+919812345678' : null,
      'phone_verified_at': phone ? '2026-11-01T10:00:00Z' : null,
      'name': name,
      'gender': gender,
      'email': null,
      'dob': null,
      'bio': null,
      'photo_url': null,
      'onboarded_at': onboarded ? '2026-11-01T10:00:00Z' : null,
      'rating_avg': null,
      'rating_count': 0,
      'created_at': '2026-11-01T10:00:00Z',
    };

Map<String, Object?> authResponse(Map<String, Object?> user) => {
      'access_token': 'a1',
      'access_expires_at': '2026-11-14T10:15:00Z',
      'refresh_token': 'r1',
      'refresh_expires_at': '2027-01-13T10:00:00Z',
      'user': user,
    };

/// Lets fake HTTP calls finish without running the 1 s resend countdown to the end
/// (pumpAndSettle would, since every tick schedules a frame).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}
