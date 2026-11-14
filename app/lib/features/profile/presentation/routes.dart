import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../shell/presentation/placeholder_tab.dart';

/// Tab branch for Profile. Root must stay at Routes.profile.
final profileRoutes = <RouteBase>[
  GoRoute(path: Routes.profile, builder: (_, _) => const PlaceholderTab(title: 'Profile', note: 'Your profile and vehicles.')),
];
