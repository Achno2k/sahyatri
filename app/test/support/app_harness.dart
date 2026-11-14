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

Map<String, Object?> meJson({bool onboarded = true}) => {
      'id': 'u1',
      'name': 'Aditya Patel',
      'phone': '+919812345678',
      'gender': 'male',
      'onboarded_at': onboarded ? '2026-11-01T10:00:00Z' : null,
    };

Finder navLabel(String label) => find.descendant(of: find.byType(NavigationBar), matching: find.text(label));
