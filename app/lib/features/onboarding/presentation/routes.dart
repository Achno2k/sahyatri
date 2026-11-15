import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import 'onboarding_screen.dart';

/// Onboarding flow: Routes.onboarding and anything under it.
final onboardingRoutes = <RouteBase>[
  GoRoute(path: Routes.onboarding, builder: (_, _) => const OnboardingScreen()),
];
