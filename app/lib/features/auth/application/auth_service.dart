import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';
import '../data/social_auth.dart';

/// `platform` field the sign-in endpoints require.
String get platformName => defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

/// Seconds until the server allows another code (OtpSent.resend_after_s).
int resendAfter(Object? otpSent) => (otpSent as Map<String, dynamic>)['resend_after_s'] as int? ?? 30;

/// User-facing text for an auth or phone-verify failure.
String authErrorText(ApiException e) {
  if (e is! ApiError) return e.message;
  return switch (e.code) {
    'otp_invalid' => "That code isn't right. Check the SMS and try again.",
    'otp_expired' => 'This code has expired. Tap "Resend code" to get a new one.',
    'rate_limited' => 'Too many attempts. Please wait a few minutes and try again.',
    'phone_taken' => 'This number belongs to another Sahyatri account. Use a different number.',
    'account_deleted' => 'This account has been deleted.',
    'invalid_id_token' => 'Sign-in failed. Please try again.',
    'validation_error' => e.fields.values.firstOrNull ?? e.message,
    _ => e.message,
  };
}

final authServiceProvider = Provider<AuthService>(AuthService.new);

/// Sign-in calls. Each successful one hands the AuthResponse to the session; the router does the rest.
class AuthService {
  AuthService(this._ref);
  final Ref _ref;

  ApiClient get _api => _ref.read(apiClientProvider);

  Future<int> sendCode(String phone) async =>
      resendAfter(await _api.post('/auth/otp/send', data: {'phone': phone}, auth: false));

  Future<void> verifyCode(String phone, String code) => _signIn(
        _api.post('/auth/otp/verify', data: {'phone': phone, 'code': code, 'platform': platformName}, auth: false),
      );

  Future<void> google() => _social('google', _ref.read(socialAuthProvider).google);

  Future<void> apple() => _social('apple', _ref.read(socialAuthProvider).apple);

  Future<void> _social(String provider, Future<SocialCredential?> Function(String hashedNonce) sheet) async {
    final nonce = _nonce();
    final cred = await sheet(sha256.convert(utf8.encode(nonce)).toString());
    if (cred == null) return; // user cancelled
    final name = cred.name;
    await _signIn(_api.post('/auth/$provider', auth: false, data: {
      'id_token': cred.idToken,
      'nonce': nonce,
      'platform': platformName,
      if (name != null) 'name': name.length > 60 ? name.substring(0, 60) : name,
    }));
  }

  Future<void> _signIn(Future<dynamic> response) async =>
      _ref.read(sessionProvider.notifier).signIn(await response as Map<String, dynamic>);

  static String _nonce() {
    final r = Random.secure();
    return base64UrlEncode(List.generate(32, (_) => r.nextInt(256))).replaceAll('=', '');
  }
}
