import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/auth/presentation/routes.dart';
import '../features/auth/presentation/splash_screen.dart';
import '../features/inbox/presentation/routes.dart';
import '../features/onboarding/presentation/routes.dart';
import '../features/profile/presentation/routes.dart';
import '../features/publish/presentation/routes.dart';
import '../features/rides/presentation/routes.dart';
import '../features/search/presentation/routes.dart';
import '../features/shell/presentation/home_shell.dart';
import 'auth/session.dart';
import 'routes.dart';

export 'routes.dart';

bool _under(String location, String root) => location == root || location.startsWith('$root/');

/// Where [status] must send a user who is at [location]; null to stay.
String? authRedirect(AuthStatus status, String location) {
  final atSplash = location == Routes.splash;
  final atPublic = location == Routes.welcome || _under(location, Routes.login);
  final atOnboarding = _under(location, Routes.onboarding);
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

  return GoRouter(
    initialLocation: Routes.search,
    refreshListenable: status,
    redirect: (_, state) => authRedirect(status.value, state.matchedLocation),
    routes: [
      GoRoute(path: Routes.splash, builder: (_, _) => const SplashScreen()),
      ...authRoutes,
      ...onboardingRoutes,
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => HomeShell(shell: shell),
        branches: [
          StatefulShellBranch(routes: searchRoutes),
          StatefulShellBranch(routes: publishRoutes),
          StatefulShellBranch(routes: ridesRoutes),
          StatefulShellBranch(routes: inboxRoutes),
          StatefulShellBranch(routes: profileRoutes),
        ],
      ),
    ],
  );
});
