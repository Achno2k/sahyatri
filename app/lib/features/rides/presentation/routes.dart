import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../trip/presentation/routes.dart';
import 'booking_screen.dart';
import 'my_ride_screen.dart';
import 'your_rides_screen.dart';

/// Tab branch for Your rides. Root must stay at Routes.rides.
/// Children match Routes.myRide(id) and Routes.booking(id); trip screens nest under them.
final ridesRoutes = <RouteBase>[
  GoRoute(
    path: Routes.rides,
    builder: (_, _) => const YourRidesScreen(),
    routes: [
      GoRoute(path: 'ride/:id', builder: (_, s) => MyRideScreen(id: s.pathParameters['id']!), routes: ownerTripRoutes),
      GoRoute(path: 'booking/:id', builder: (_, s) => BookingScreen(id: s.pathParameters['id']!), routes: bookingTripRoutes),
    ],
  ),
];
