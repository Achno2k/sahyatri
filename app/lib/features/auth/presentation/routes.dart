import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import 'login_screen.dart';
import 'welcome_screen.dart';

/// Signed-out routes: Routes.welcome and anything under Routes.login.
final authRoutes = <RouteBase>[
  GoRoute(path: Routes.welcome, builder: (_, _) => const WelcomeScreen()),
  GoRoute(path: Routes.login, builder: (_, _) => const LoginScreen()),
];
