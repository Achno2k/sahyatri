import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../trip/data/trip_models.dart' show MeetPoint, TripPhase;

/// openapi `RideSummary` (and the `Ride` fields the driver screen uses).
class RideSummary {
  RideSummary.fromJson(Map<String, dynamic> j)
      : json = j,
        id = j['id'] as String,
        from = (j['origin'] as Map)['name'] as String,
        to = (j['destination'] as Map)['name'] as String,
        departAt = DateTime.parse(j['depart_at'] as String),
        seatsTotal = j['seats_total'] as int,
        seatsLeft = j['seats_left'] as int,
        pricePaise = j['price_paise'] as int,
        feePaise = j['fee_paise'] as int,
        bookingMode = j['booking_mode'] as String,
        status = j['status'] as String,
        driverName = (j['driver'] as Map)['name'] as String,
        vehicle = _vehicle(j['vehicle'] as Map),
        note = j['note'] as String?,
        pendingRequests = j['pending_requests'] as int?,
        confirmedSeats = j['confirmed_seats'] as int?,
        tripPhase = TripPhase.parse(j['trip_phase']);

  /// Raw fields, for shared widgets that read the API shape (RouteTimeline).
  final Map<String, dynamic> json;
  final String id;
  final String from;
  final String to;
  final DateTime departAt;
  final int seatsTotal;
  final int seatsLeft;
  final int pricePaise;
  final int feePaise;
  final String bookingMode;
  final String status;
  final String driverName;
  final String vehicle;
  final String? note;

  /// Driver only (GET /me/rides, /rides/{id}); null elsewhere and on APIs without these fields.
  final int? pendingRequests;
  final int? confirmedSeats;
  final TripPhase tripPhase;

  static String _vehicle(Map v) => [
        '${v['make']} ${v['model']} · ${v['color']}',
        if (v['plate'] != null) v['plate'],
      ].join(' · ');
}

/// openapi `Booking`.
class Booking {
  Booking.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        ride = RideSummary.fromJson(j['ride'] as Map<String, dynamic>),
        passengerId = (j['passenger'] as Map)['id'] as String?,
        passengerName = (j['passenger'] as Map)['name'] as String,
        seats = j['seats'] as int,
        seatPricePaise = j['seat_price_paise'] as int,
        feeTotalPaise = j['fee_total_paise'] as int,
        status = j['status'] as String,
        canRate = j['can_rate'] as bool? ?? false,
        myStars = (j['my_rating'] as Map?)?['stars'] as int?,
        refundPaise = (j['refund'] as Map?)?['amount_paise'] as int?,
        pickup = MeetPoint.maybe(j['pickup']),
        drop = MeetPoint.maybe(j['drop']);

  final String id;
  final RideSummary ride;
  final String? passengerId;
  final String passengerName;
  final int seats;
  final int seatPricePaise;
  final int feeTotalPaise;
  final String status;
  final bool canRate;

  /// Stars the caller gave on this booking (`my_rating`), null when not rated.
  final int? myStars;
  final int? refundPaise;

  /// Exact points: for the passenger only while confirmed or completed.
  final MeetPoint? pickup;
  final MeetPoint? drop;

  /// Booked with the fee on (an amount was charged in app).
  bool get feePaid => feeTotalPaise > 0;

  /// Passenger can still cancel.
  bool get isLive => const {'awaiting_payment', 'pending_approval', 'confirmed'}.contains(status);
}

const bookingStatusLabel = {
  'awaiting_payment': 'Waiting for payment',
  'pending_approval': 'Waiting for the driver',
  'confirmed': 'Confirmed',
  'declined': 'Declined',
  'expired': 'Expired',
  'cancelled': 'Cancelled',
  'completed': 'Completed',
};

const rideStatusLabel = {
  'scheduled': 'Scheduled',
  'in_progress': 'In progress',
  'completed': 'Completed',
  'cancelled': 'Cancelled',
};

List<T> _items<T>(Object? body, T Function(Map<String, dynamic>) f) =>
    [for (final i in (body as Map)['items'] as List) f(i as Map<String, dynamic>)];

final ridesRepoProvider = Provider((ref) => RidesRepo(ref.watch(apiClientProvider)));

/// GET /me/rides?tab= (upcoming | past | cancelled).
final myRidesProvider = FutureProvider.autoDispose.family<List<RideSummary>, String>(
  (ref, tab) async => _items(await ref.watch(apiClientProvider).get('/me/rides', query: {'tab': tab}), RideSummary.fromJson),
);

/// GET /me/bookings?tab= (upcoming | past | cancelled).
final myBookingsProvider = FutureProvider.autoDispose.family<List<Booking>, String>(
  (ref, tab) async => _items(await ref.watch(apiClientProvider).get('/me/bookings', query: {'tab': tab}), Booking.fromJson),
);

final rideProvider = FutureProvider.autoDispose.family<RideSummary, String>(
  (ref, id) async => RideSummary.fromJson((await ref.watch(apiClientProvider).get('/rides/$id')) as Map<String, dynamic>),
);

final rideBookingsProvider = FutureProvider.autoDispose.family<List<Booking>, String>(
  (ref, id) async => _items(await ref.watch(apiClientProvider).get('/rides/$id/bookings'), Booking.fromJson),
);

final bookingProvider = FutureProvider.autoDispose.family<Booking, String>(
  (ref, id) async => Booking.fromJson((await ref.watch(apiClientProvider).get('/bookings/$id')) as Map<String, dynamic>),
);

/// Writes. Each throws [ApiException]; callers refresh the providers they show.
class RidesRepo {
  RidesRepo(this._api);
  final ApiClient _api;

  Future<void> cancelRide(String id) => _api.post('/rides/$id/cancel');
  Future<void> completeRideDev(String id) => _api.post('/dev/rides/$id/complete');
  Future<void> accept(String bookingId) => _api.post('/bookings/$bookingId/accept');
  Future<void> decline(String bookingId) => _api.post('/bookings/$bookingId/decline');
  Future<void> cancelBooking(String bookingId) => _api.post('/bookings/$bookingId/cancel');

  Future<void> rate(String bookingId, int stars, String? comment) =>
      _api.post('/bookings/$bookingId/rating', data: {'stars': stars, 'comment': comment});
}
