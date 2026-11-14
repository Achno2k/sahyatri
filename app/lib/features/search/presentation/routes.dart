import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import 'pay_screen.dart';
import 'ride_detail_screen.dart';
import 'search_screen.dart';

/// Tab branch for Search. Root must stay at Routes.search.
/// Ride detail: /search/ride/:id?seats=n. Payment: /search/booking/:id/pay.
final searchRoutes = <RouteBase>[
  GoRoute(
    path: Routes.search,
    builder: (_, _) => const SearchScreen(),
    routes: [
      GoRoute(
        path: 'ride/:id',
        builder: (_, s) => RideDetailScreen(
          rideId: s.pathParameters['id']!,
          seats: int.tryParse(s.uri.queryParameters['seats'] ?? '') ?? 1,
        ),
      ),
      GoRoute(path: 'booking/:id/pay', builder: (_, s) => PayScreen(bookingId: s.pathParameters['id']!)),
    ],
  ),
];
