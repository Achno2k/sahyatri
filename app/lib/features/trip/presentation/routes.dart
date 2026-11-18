import 'package:go_router/go_router.dart';

import 'arrived_screen.dart';
import 'live_trip_screen.dart';
import 'owner_trip_screen.dart';
import 'pickup_screen.dart';

/// Children of the rides branch's `ride/:id` route (Routes.ownerTrip).
final ownerTripRoutes = <RouteBase>[
  GoRoute(
    path: 'trip',
    builder: (_, s) => OwnerTripScreen(rideId: s.pathParameters['id']!),
  ),
];

/// Children of the rides branch's `booking/:id` route (Routes.pickup, Routes.liveTrip, Routes.arrived).
final bookingTripRoutes = <RouteBase>[
  GoRoute(
    path: 'pickup',
    builder: (_, s) => PickupScreen(bookingId: s.pathParameters['id']!),
  ),
  GoRoute(
    path: 'live',
    builder: (_, s) => LiveTripScreen(bookingId: s.pathParameters['id']!),
  ),
  GoRoute(
    path: 'arrived',
    builder: (_, s) => ArrivedScreen(bookingId: s.pathParameters['id']!),
  ),
];
