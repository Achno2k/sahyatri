import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/auth/presentation/splash_screen.dart';
import '../features/auth/presentation/welcome_screen.dart';
import '../features/onboarding/presentation/onboarding_screen.dart';
import '../features/shell/presentation/home_shell.dart';
import '../features/shell/presentation/placeholder_tab.dart';
import 'auth/session.dart';

abstract final class Routes {
  static const splash = '/splash';
  static const welcome = '/welcome';
  static const login = '/login';
  static const onboarding = '/onboarding';
  static const search = '/search';
  static const publish = '/publish';
  static const rides = '/rides';
  static const inbox = '/inbox';
  static const profile = '/profile';
}

/// Where [status] must send a user who is at [location]; null to stay.
String? authRedirect(AuthStatus status, String location) {
  final atSplash = location == Routes.splash;
  final atPublic = location == Routes.welcome || location.startsWith(Routes.login);
  final atOnboarding = location == Routes.onboarding;
  switch (status) {
    case AuthStatus.unknown:
    case AuthStatus.unreachable:
      return atSplash ? null : Routes.splash;
    case AuthStatus.signedOut:
      return atPublic ? null : Routes.welcome;
    case AuthStatus.needsOnboarding:
      return atOnboarding ? null : Routes.onboarding;
    case AuthStatus.signedIn:
      return atSplash || atPublic || atOnboarding ? Routes.search : null;
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final status = ValueNotifier(ref.read(sessionProvider));
  ref.listen(sessionProvider, (_, s) => status.value = s);
  ref.onDispose(status.dispose);

  StatefulShellBranch tab(String path, Widget screen) =>
      StatefulShellBranch(routes: [GoRoute(path: path, builder: (_, _) => screen)]);

  return GoRouter(
    initialLocation: Routes.search,
    refreshListenable: status,
    redirect: (_, state) => authRedirect(status.value, state.matchedLocation),
    routes: [
      GoRoute(path: Routes.splash, builder: (_, _) => const SplashScreen()),
      GoRoute(path: Routes.welcome, builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: Routes.onboarding, builder: (_, _) => const OnboardingScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => HomeShell(shell: shell),
        branches: [
          tab(Routes.search, const PlaceholderTab(title: 'Search', note: 'Find a ride between cities.')),
          tab(Routes.publish, const PlaceholderTab(title: 'Publish', note: 'Offer seats in your car.')),
          tab(Routes.rides, const PlaceholderTab(title: 'Your rides', note: 'Rides you booked or published.')),
          tab(Routes.inbox, const PlaceholderTab(title: 'Inbox', note: 'Messages with co-travellers.')),
          tab(Routes.profile, const PlaceholderTab(title: 'Profile', note: 'Your profile and vehicles.')),
        ],
      ),
    ],
  );
});
