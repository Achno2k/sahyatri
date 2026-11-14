import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../shell/presentation/placeholder_tab.dart';

/// Tab branch for Your rides. Root must stay at Routes.rides.
final ridesRoutes = <RouteBase>[
  GoRoute(path: Routes.rides, builder: (_, _) => const PlaceholderTab(title: 'Your rides', note: 'Rides you booked or published.')),
];
