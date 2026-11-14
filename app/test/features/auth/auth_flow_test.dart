import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/features/auth/data/social_auth.dart';
import 'package:sahyatri/features/auth/presentation/welcome_screen.dart';
import 'package:sahyatri/features/onboarding/presentation/onboarding_screen.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../../support/app_harness.dart' show navLabel;
import '../../support/fake_api.dart';
import 'harness.dart';

class FakeSocial implements SocialAuth {
  FakeSocial([this.result = (idToken: 'id-tok', name: null), this.googleConfigured = true]);
  final SocialCredential? result;
  @override
  final bool googleConfigured;
  final hashedNonces = <String>[];

  @override
  Future<SocialCredential?> google(String hashedNonce) async {
    hashedNonces.add(hashedNonce);
    return result;
  }

  @override
  Future<SocialCredential?> apple(String hashedNonce) => google(hashedNonce);
}

Map<String, dynamic> body(FakeApi api, String key) =>
    api.calls.lastWhere((r) => '${r.method} ${r.path}' == key).data as Map<String, dynamic>;

FakeApi otpApi({required FakeHandler verify, Map<String, Object?>? user}) => FakeApi({
      'POST /auth/otp/send': (_) => (200, {'expires_in_s': 300, 'resend_after_s': 30}),
      'POST /auth/otp/verify': verify,
      'GET /me': (_) => (200, user ?? me()),
    });

Future<void> openCodeStep(WidgetTester tester) async {
  await tester.tap(find.text('Continue with phone'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(const Key('phone-field')), '9812345678');
  await tester.tap(find.text('Send code'));
  await settle(tester);
}

void main() {
  testWidgets('phone -> OTP -> onboarded user lands on Search', (tester) async {
    final api = otpApi(verify: (_) => (200, authResponse(me(onboarded: true, name: 'Asha', gender: 'female'))));
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);

    expect(body(api, 'POST /auth/otp/send'), {'phone': '+919812345678'});
    expect(find.text('Code sent to +91 98123 45678'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('code-field')), '123456'); // 6 digits submit on their own
    await tester.pumpAndSettle();

    expect(body(api, 'POST /auth/otp/verify'), {'phone': '+919812345678', 'code': '123456', 'platform': 'android'});
    expect(api.calls.lastWhere((r) => r.path == '/auth/otp/verify').headers['Authorization'], isNull,
        reason: 'sign-in calls carry no token');
    expect(navLabel('Search'), findsOneWidget);
  });

  testWidgets('phone -> OTP -> new user goes to onboarding', (tester) async {
    final api = otpApi(verify: (_) => (200, authResponse(me())));
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);
    await tester.enterText(find.byKey(const Key('code-field')), '123456');
    await tester.pumpAndSettle();

    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('wrong and expired codes show clear messages and keep the user on the code step', (tester) async {
    var code = 'otp_invalid';
    final api = otpApi(verify: (_) => (400, envelope(code, 'x')));
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);

    await tester.enterText(find.byKey(const Key('code-field')), '000000');
    await settle(tester);
    expect(find.text("That code isn't right. Check the SMS and try again."), findsOneWidget);

    code = 'otp_expired';
    await tester.enterText(find.byKey(const Key('code-field')), '111111');
    await settle(tester);
    expect(find.text('This code has expired. Tap "Resend code" to get a new one.'), findsOneWidget);
    expect(find.byKey(const Key('code-field')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('code-field')), '1'); // editing clears the error
    await tester.pump();
    expect(find.text('This code has expired. Tap "Resend code" to get a new one.'), findsNothing);
  });

  testWidgets('rate limited send shows a wait message', (tester) async {
    final api = FakeApi({'POST /auth/otp/send': (_) => (429, envelope('rate_limited', 'x'))});
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);

    expect(find.text('Too many attempts. Please wait a few minutes and try again.'), findsOneWidget);
    expect(find.byKey(const Key('phone-field')), findsOneWidget);
  });

  testWidgets('bad number is rejected before any request', (tester) async {
    final api = FakeApi();
    await pumpAuthApp(tester, api);
    await tester.tap(find.text('Continue with phone'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('phone-field')), '12345');
    await tester.tap(find.text('Send code'));
    await tester.pump();

    expect(find.text('Enter a valid 10-digit mobile number'), findsOneWidget);
    expect(api.count('POST /auth/otp/send'), 0);
  });

  testWidgets('resend is locked for 30 s, then sends a new code', (tester) async {
    final api = otpApi(verify: (_) => (400, envelope('otp_invalid', 'x')));
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);

    expect(find.text('Resend code in 30s'), findsOneWidget);
    expect(find.text('Resend code'), findsNothing);

    await tester.pump(const Duration(seconds: 29));
    expect(find.text('Resend code in 1s'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Resend code'));
    await settle(tester);

    expect(api.count('POST /auth/otp/send'), 2);
    expect(find.text('Resend code in 30s'), findsOneWidget);
  });

  testWidgets('Google sends the token and the raw nonce whose sha256 went to Google', (tester) async {
    final social = FakeSocial();
    final api = FakeApi({
      'POST /auth/google': (_) => (200, authResponse(me(onboarded: true, name: 'Asha', gender: 'female'))),
      'GET /me': (_) => (200, me(onboarded: true)),
    });
    await pumpAuthApp(tester, api, social: social);
    expect(find.byType(SignInWithAppleButton), findsNothing, reason: 'Apple is iOS only');

    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();

    final sent = body(api, 'POST /auth/google');
    expect(sent['id_token'], 'id-tok');
    expect(sent['platform'], 'android');
    expect(sent.containsKey('name'), isFalse);
    expect((sent['nonce'] as String).length, greaterThanOrEqualTo(16));
    expect(social.hashedNonces.single, sha256.convert(utf8.encode(sent['nonce'] as String)).toString());
    expect(navLabel('Search'), findsOneWidget);
  });

  testWidgets('Apple on iOS passes the first-sign-in name', (tester) async {
    final social = FakeSocial((idToken: 'apple-tok', name: 'Asha Rao'));
    final api = FakeApi({
      'POST /auth/apple': (_) => (200, authResponse(me(phone: false, name: 'Asha Rao'))),
      'GET /me': (_) => (200, me(phone: false, name: 'Asha Rao')),
    });
    await pumpAuthApp(tester, api, social: social);
    await tester.tap(find.byType(SignInWithAppleButton));
    await tester.pumpAndSettle();

    final sent = body(api, 'POST /auth/apple');
    expect(sent['id_token'], 'apple-tok');
    expect(sent['platform'], 'ios');
    expect(sent['name'], 'Asha Rao');
    expect(social.hashedNonces.single, sha256.convert(utf8.encode(sent['nonce'] as String)).toString());
    expect(find.byType(OnboardingScreen), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('cancelled Google sheet stays on welcome without a request', (tester) async {
    final api = FakeApi();
    await pumpAuthApp(tester, api, social: FakeSocial(null));
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();

    expect(api.count('POST /auth/google'), 0);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  testWidgets('rejected Google token shows a message', (tester) async {
    final api = FakeApi({'POST /auth/google': (_) => (401, envelope('invalid_id_token', 'x'))});
    await pumpAuthApp(tester, api, social: FakeSocial());
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();

    expect(find.text('Sign-in failed. Please try again.'), findsOneWidget);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });
  testWidgets('a code rejected after the user left the screen is ignored', (tester) async {
    final reply = Completer<(int, Object?)>();
    final api = otpApi(verify: (_) => reply.future);
    await pumpAuthApp(tester, api);
    await openCodeStep(tester);
    await tester.enterText(find.byKey(const Key('code-field')), '000000');
    await settle(tester);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    reply.complete((400, envelope('otp_invalid', 'x')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  testWidgets('Google button is hidden when the build has no Google client ID', (tester) async {
    await pumpAuthApp(tester, FakeApi(), social: FakeSocial(null, false));
    expect(find.text('Continue with Google'), findsNothing);
    expect(find.text('Continue with phone'), findsOneWidget);
  });

  test('real provider needs the client ID for the platform', () {
    expect(const PluginSocialAuth().googleConfigured, isFalse, reason: 'tests build without dart-defines');
  });
}
