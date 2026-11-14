import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../api/api_exception.dart';
import '../api/token_store.dart';

enum AuthStatus {
  /// Reading tokens / fetching /me at launch.
  unknown,

  /// Have tokens but /me failed (offline, server down). Splash offers retry.
  unreachable,
  signedOut,

  /// Signed in, but name, gender or verified phone is missing.
  needsOnboarding,
  signedIn,
}

final sessionProvider = NotifierProvider<SessionController, AuthStatus>(SessionController.new);

class SessionController extends Notifier<AuthStatus> {
  ApiClient get _api => ref.read(apiClientProvider);
  TokenStore get _tokens => ref.read(tokenStoreProvider);

  @override
  AuthStatus build() {
    ref.watch(apiClientProvider).onSessionExpired = () => state = AuthStatus.signedOut;
    Future.microtask(restore);
    return AuthStatus.unknown;
  }

  Future<void> restore() async {
    state = AuthStatus.unknown;
    if (await _tokens.read() == null) {
      state = AuthStatus.signedOut;
      return;
    }
    await reloadMe();
  }

  /// Store tokens from an AuthResponse body (`/auth/otp/verify`, `/auth/google`, `/auth/apple`)
  /// and route by the returned user's onboarding state.
  Future<void> signIn(Map<String, dynamic> authResponse) async {
    await _tokens.save(Tokens.fromJson(authResponse));
    state = _statusFor(authResponse['user'] as Map<String, dynamic>);
  }

  /// Apply a fresh /me body (after PATCH /me or phone verify) without another request.
  void updateFromMe(Map<String, dynamic> me) => state = _statusFor(me);

  AuthStatus _statusFor(Map<String, dynamic> me) =>
      me['onboarded_at'] == null ? AuthStatus.needsOnboarding : AuthStatus.signedIn;

  /// Re-read /me and set the status from `onboarded_at`. Returns the /me body.
  Future<Map<String, dynamic>?> reloadMe() async {
    try {
      final me = (await _api.get('/me')) as Map<String, dynamic>;
      state = _statusFor(me);
      return me;
    } on ApiError catch (e) {
      if (e.isUnauthorized) {
        await _tokens.clear();
        state = AuthStatus.signedOut;
      } else {
        state = AuthStatus.unreachable;
      }
    } on NetworkError {
      state = AuthStatus.unreachable;
    }
    return null;
  }

  /// Revoke the session server side (best effort) and wipe local tokens.
  Future<void> signOut() async {
    if (await _tokens.read() != null) {
      try {
        await _api.post('/auth/logout');
      } on ApiException {
        // Offline or already revoked: local sign-out still happens.
      }
    }
    await _tokens.clear();
    state = AuthStatus.signedOut;
  }
}
