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

  /// Bumped whenever the session is replaced or ended; results of older calls are dropped.
  int _gen = 0;

  @override
  AuthStatus build() {
    ref.watch(apiClientProvider).onSessionExpired = () => _end();
    Future.microtask(restore);
    return AuthStatus.unknown;
  }

  void _end() {
    _gen++;
    state = AuthStatus.signedOut;
  }

  Future<void> restore() async {
    final gen = ++_gen;
    state = AuthStatus.unknown;
    Tokens? t;
    try {
      t = await _tokens.read();
    } catch (_) {
      // Unreadable Keychain/Keystore entry: start clean rather than spin on the splash.
      await _tokens.clear();
    }
    if (gen != _gen) return;
    if (t == null) {
      state = AuthStatus.signedOut;
      return;
    }
    await reloadMe();
  }

  /// Store tokens from an AuthResponse body (`/auth/otp/verify`, `/auth/google`, `/auth/apple`)
  /// and route by the returned user's onboarding state.
  Future<void> signIn(Map<String, dynamic> authResponse) async {
    _gen++;
    await _tokens.save(Tokens.fromJson(authResponse));
    state = _statusFor(authResponse['user'] as Map<String, dynamic>);
  }

  /// Apply a fresh /me body (after PATCH /me or phone verify) without another request.
  void updateFromMe(Map<String, dynamic> me) {
    _gen++;
    state = _statusFor(me);
  }

  AuthStatus _statusFor(Map<String, dynamic> me) =>
      me['onboarded_at'] == null ? AuthStatus.needsOnboarding : AuthStatus.signedIn;

  /// Re-read /me and set the status from `onboarded_at`. Returns the /me body, or null when it
  /// failed or the session changed meanwhile. Offline after launch keeps the current status.
  Future<Map<String, dynamic>?> reloadMe() async {
    final gen = _gen;
    try {
      final me = (await _api.get('/me')) as Map<String, dynamic>;
      if (gen != _gen) return null;
      state = _statusFor(me);
      return me;
    } on ApiException catch (e) {
      if (gen != _gen) return null;
      if (e is ApiError && e.isUnauthorized) {
        await _tokens.clear();
        _end();
      } else if (state == AuthStatus.unknown) {
        state = AuthStatus.unreachable;
      }
    }
    return null;
  }

  /// Revoke the session server side (best effort) and wipe local tokens.
  Future<void> signOut() async {
    _gen++;
    if (await _tokens.read() != null) {
      try {
        await _api.post('/auth/logout');
      } on ApiException {
        // Offline or already revoked: local sign-out still happens.
      }
    }
    await _tokens.clear();
    _end();
  }
}
