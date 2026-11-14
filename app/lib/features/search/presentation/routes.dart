import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../shell/presentation/placeholder_tab.dart';

/// Tab branch for Search. Root must stay at Routes.search.
final searchRoutes = <RouteBase>[
  GoRoute(path: Routes.search, builder: (_, _) => const PlaceholderTab(title: 'Search', note: 'Find a ride between cities.')),
];
