import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../vehicles/presentation/vehicle_form_screen.dart';
import '../../vehicles/presentation/vehicles_screen.dart';
import 'edit_profile_screen.dart';
import 'profile_screen.dart';

/// Tab branch for Profile. Root must stay at Routes.profile.
final profileRoutes = <RouteBase>[
  GoRoute(
    path: Routes.profile,
    builder: (_, _) => const ProfileScreen(),
    routes: [
      GoRoute(path: 'edit', builder: (_, _) => const EditProfileScreen()),
      GoRoute(
        path: 'vehicles',
        builder: (_, _) => const VehiclesScreen(),
        routes: [
          GoRoute(path: 'add', builder: (_, _) => const VehicleFormScreen()),
          GoRoute(path: ':id', builder: (_, s) => VehicleFormScreen(id: s.pathParameters['id'])),
        ],
      ),
    ],
  ),
];
