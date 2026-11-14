import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/main.dart';

import 'fake_api.dart';

/// Pumps the real app against [api] with secure storage seeded from [tokens].
Future<ProviderContainer> pumpApp(WidgetTester tester, FakeApi api, {Tokens? tokens}) async {
  FlutterSecureStorage.setMockInitialValues(
    tokens == null ? {} : {'access_token': tokens.access, 'refresh_token': tokens.refresh},
  );
  final container = ProviderContainer(overrides: [
    apiClientProvider.overrideWith(
      (ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api),
    ),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  return container;
}

/// A spec-complete `Me` body (openapi `Me`).
Map<String, Object?> meJson({bool onboarded = true}) => {
      'id': 'u1',
      'phone': '+919812345678',
      'phone_verified_at': onboarded ? '2026-11-01T09:58:00Z' : null,
      'name': 'Aditya Patel',
      'gender': 'male',
      'email': null,
      'dob': null,
      'bio': null,
      'photo_url': null,
      'onboarded_at': onboarded ? '2026-11-01T10:00:00Z' : null,
      'rating_avg': null,
      'rating_count': 0,
      'created_at': '2026-11-01T09:55:00Z',
    };

Finder navLabel(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));
