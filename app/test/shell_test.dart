import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/features/auth/presentation/welcome_screen.dart';
import 'package:sahyatri/features/onboarding/presentation/onboarding_screen.dart';

import 'support/app_harness.dart';
import 'support/fake_api.dart';

void main() {
  testWidgets('no tokens: lands on welcome', (tester) async {
    await pumpApp(tester, FakeApi());
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  testWidgets('onboarded user sees five tabs and can switch', (tester) async {
    final api = FakeApi({'GET /me': (r) => (200, meJson())});
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    for (final label in ['Search', 'Publish', 'Your rides', 'Inbox', 'Profile']) {
      expect(navLabel(label), findsOneWidget);
    }
    await tester.tap(navLabel('Inbox'));
    await tester.pumpAndSettle();
    // Tab screens belong to features; the shell only promises the selected tab.
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 3);
  });

  testWidgets('user without onboarded_at goes to onboarding', (tester) async {
    final api = FakeApi({'GET /me': (r) => (200, meJson(onboarded: false))});
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('dead session at launch goes to welcome', (tester) async {
    final api = FakeApi({
      'GET /me': (r) => (401, envelope('unauthorized', 'x')),
      'POST /auth/refresh': (r) => (401, envelope('session_revoked', 'x')),
    });
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  testWidgets('offline at launch shows retry, retry recovers', (tester) async {
    var online = false;
    final api = FakeApi({'GET /me': (r) => online ? (200, meJson()) : (503, envelope('unavailable', 'down'))});
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    expect(find.text('Try again'), findsOneWidget);
    online = true;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(navLabel('Search'), findsOneWidget);
  });
}
