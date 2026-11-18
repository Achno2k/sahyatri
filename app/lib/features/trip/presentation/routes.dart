import 'package:go_router/go_router.dart';

import 'owner_trip_screen.dart';

/// Children of the rides branch's `ride/:id` route (Routes.ownerTrip).
final ownerTripRoutes = <RouteBase>[
  GoRoute(
    path: 'trip',
    builder: (_, s) => OwnerTripScreen(rideId: s.pathParameters['id']!),
  ),
];

/// Children of the rides branch's `booking/:id` route (Routes.pickup, Routes.liveTrip, Routes.arrived).
final bookingTripRoutes = <RouteBase>[];
