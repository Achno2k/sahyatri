import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/features/auth/presentation/welcome_screen.dart';

import '../../support/app_harness.dart' show navLabel;
import '../../support/fake_api.dart';
import '../auth/harness.dart';

const _tokens = Tokens('a1', 'r1');

Map<String, dynamic> body(FakeApi api, String key) =>
    api.calls.lastWhere((r) => '${r.method} ${r.path}' == key).data as Map<String, dynamic>;

Finder button(String label) => find.widgetWithText(FilledButton, label);

void main() {
  testWidgets('saves name and gender with PATCH /me and moves on', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, me()),
      'PATCH /me': (_) => (200, me(onboarded: true, name: 'Asha Rao', gender: 'female')),
    });
    await pumpAuthApp(tester, api, tokens: _tokens);

    await tester.enterText(find.byKey(const Key('name-field')), '  Asha Rao ');
    await tester.tap(find.text('Female'));
    await tester.tap(button('Save and continue'));
    await tester.pumpAndSettle();

    expect(body(api, 'PATCH /me'), {'name': 'Asha Rao', 'gender': 'female'});
    expect(navLabel('Search'), findsOneWidget);
  });

  testWidgets('prefills the provider name and checks required fields locally', (tester) async {
    final api = FakeApi({'GET /me': (_) => (200, me(name: 'Asha Rao'))});
    await pumpAuthApp(tester, api, tokens: _tokens);

    expect(find.text('Asha Rao'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('name-field')), '   ');
    await tester.tap(button('Save and continue'));
    await tester.pump();

    expect(find.text('Enter your name'), findsOneWidget);
    expect(find.text('Choose one'), findsOneWidget);
    expect(api.count('PATCH /me'), 0);
  });

  testWidgets('server field errors show under the field', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, me()),
      'PATCH /me': (_) => (422, envelope('validation_error', 'x', {'name': 'must be at most 60 characters'})),
    });
    await pumpAuthApp(tester, api, tokens: _tokens);

    await tester.enterText(find.byKey(const Key('name-field')), 'Asha');
    await tester.tap(find.text('Other'));
    await tester.tap(button('Save and continue'));
    await tester.pumpAndSettle();

    expect(find.text('Must be at most 60 characters'), findsOneWidget);
  });

  testWidgets('social sign-up must verify a phone; a taken number says so', (tester) async {
    var taken = true;
    final api = FakeApi({
      'GET /me': (_) => (200, me(phone: false, name: 'Asha Rao')),
      'POST /me/phone/send': (_) =>
          taken ? (409, envelope('phone_taken', 'x')) : (200, {'expires_in_s': 300, 'resend_after_s': 30}),
      'POST /me/phone/verify': (_) => (200, me(name: 'Asha Rao')),
      'PATCH /me': (_) => (200, me(onboarded: true, name: 'Asha Rao', gender: 'female')),
    });
    await pumpAuthApp(tester, api, tokens: _tokens);

    expect(tester.widget<FilledButton>(button('Verify your number to continue')).onPressed, isNull);

    await tester.enterText(find.byKey(const Key('phone-field')), '9812345678');
    await tester.ensureVisible(find.text('Send code'));
    await tester.tap(find.text('Send code'));
    await settle(tester);
    expect(find.text('This number belongs to another Sahyatri account. Use a different number.'), findsOneWidget);

    taken = false;
    await tester.ensureVisible(find.text('Send code'));
    await tester.tap(find.text('Send code'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('code-field')), '123456');
    await settle(tester);

    expect(body(api, 'POST /me/phone/verify'), {'phone': '+919812345678', 'code': '123456'});
    expect(find.text('+91 98123 45678 verified'), findsOneWidget);

    await tester.tap(find.text('Female'));
    await tester.tap(button('Save and continue'));
    await tester.pumpAndSettle();

    expect(body(api, 'PATCH /me'), {'name': 'Asha Rao', 'gender': 'female'});
    expect(navLabel('Search'), findsOneWidget);
  });

  testWidgets('sign out leaves onboarding', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, me()),
      'POST /auth/logout': (_) => (204, null),
    });
    await pumpAuthApp(tester, api, tokens: _tokens);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(find.byType(WelcomeScreen), findsOneWidget);
  });
  testWidgets('a save that lands after sign out is ignored', (tester) async {
    final reply = Completer<(int, Object?)>();
    final api = FakeApi({
      'GET /me': (_) => (200, me()),
      'PATCH /me': (_) => reply.future,
      'POST /auth/logout': (_) => (204, null),
    });
    await pumpAuthApp(tester, api, tokens: _tokens);
    await tester.enterText(find.byKey(const Key('name-field')), 'Asha');
    await tester.tap(find.text('Female'));
    await tester.tap(button('Save and continue'));
    await settle(tester);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    reply.complete((200, me(onboarded: true, name: 'Asha', gender: 'female')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });
}
