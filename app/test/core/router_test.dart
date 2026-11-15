import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/auth/session.dart';
import 'package:sahyatri/core/router.dart';

void main() {
  test('unknown and unreachable hold everyone on splash', () {
    for (final s in [AuthStatus.unknown, AuthStatus.unreachable]) {
      expect(authRedirect(s, '/search'), '/splash');
      expect(authRedirect(s, '/welcome'), '/splash');
      expect(authRedirect(s, '/splash'), isNull);
    }
  });

  test('signed out: only welcome and login are reachable', () {
    expect(authRedirect(AuthStatus.signedOut, '/profile'), '/welcome');
    expect(authRedirect(AuthStatus.signedOut, '/onboarding'), '/welcome');
    expect(authRedirect(AuthStatus.signedOut, '/splash'), '/welcome');
    expect(authRedirect(AuthStatus.signedOut, '/welcome'), isNull);
    expect(authRedirect(AuthStatus.signedOut, '/login/otp'), isNull);
  });

  test('needs onboarding: forced to onboarding', () {
    expect(authRedirect(AuthStatus.needsOnboarding, '/search'), '/onboarding');
    expect(authRedirect(AuthStatus.needsOnboarding, '/welcome'), '/onboarding');
    expect(authRedirect(AuthStatus.needsOnboarding, '/onboarding'), isNull);
  });

  test('signed in: auth screens bounce to search, tabs stay', () {
    for (final p in ['/splash', '/welcome', '/login', '/onboarding']) {
      expect(authRedirect(AuthStatus.signedIn, p), '/search');
    }
    for (final p in ['/search', '/publish', '/rides', '/inbox', '/profile']) {
      expect(authRedirect(AuthStatus.signedIn, p), isNull);
    }
  });
}
