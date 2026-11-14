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

  /// Store tokens from a sign-in response, then route by onboarding state.
  Future<void> signIn(Tokens t) async {
    await _tokens.save(t);
    await reloadMe();
  }

  /// Re-read /me and set the status from `onboarded_at`. Returns the /me body.
  Future<Map<String, dynamic>?> reloadMe() async {
    try {
      final me = (await _api.get('/me')) as Map<String, dynamic>;
      state = me['onboarded_at'] == null ? AuthStatus.needsOnboarding : AuthStatus.signedIn;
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
    final t = await _tokens.read();
    if (t != null) {
      try {
        await _api.post('/auth/logout', data: {'refresh_token': t.refresh});
      } on ApiException {
        // Offline or already revoked: local sign-out still happens.
      }
    }
    await _tokens.clear();
    state = AuthStatus.signedOut;
  }
}
