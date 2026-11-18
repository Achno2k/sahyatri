import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/booking_api.dart';
import '../../../core/widgets/ink_header.dart';
import '../../trip/data/trip_repo.dart' show feeEnabledProvider;
import '../../trip/data/trip_models.dart' show MeetPoint;
import '../../trip/presentation/trip_map.dart';
import 'ride_card.dart';
import 'seat_stepper.dart';

final rideProvider = FutureProvider.autoDispose.family<Json, String>(
  (ref, id) async => (await ref.read(apiClientProvider).get('/rides/$id')) as Json,
);

/// GET /rides/{id}, choose seats, request them. Opens the pay screen with the new booking.
class RideDetailScreen extends ConsumerWidget {
  const RideDetailScreen({super.key, required this.rideId, this.seats = 1});

  final String rideId;
  final int seats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget plain(Widget child) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [const InkHeader(title: 'Ride'), Expanded(child: child)],
        );
    return Scaffold(
      body: ref.watch(rideProvider(rideId)).when(
            data: (ride) => _RideDetail(ride: ride, initialSeats: seats),
            loading: () => plain(const Center(child: CircularProgressIndicator())),
            error: (e, _) => plain(
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(e is ApiException ? bookingErrorText(e) : 'Something went wrong'),
                    TextButton(onPressed: () => ref.invalidate(rideProvider(rideId)), child: const Text('Try again')),
                  ],
                ),
              ),
            ),
          ),
    );
  }
}

const _liveBooking = {'awaiting_payment', 'pending_approval', 'confirmed'};

class _RideDetail extends ConsumerStatefulWidget {
  const _RideDetail({required this.ride, required this.initialSeats});
  final Json ride;
  final int initialSeats;

  @override
  ConsumerState<_RideDetail> createState() => _RideDetailState();
}

class _RideDetailState extends ConsumerState<_RideDetail> {
  late int _seats = widget.initialSeats.clamp(1, _max);
  String _key = const Uuid().v4(); // same key for retries of the same request; new one when seats change
  bool _busy = false;
  String? _error;

  /// Back from a booking or payment screen: the booking may have changed (cancelled, expired), so
  /// exact pickup/drop stay hidden until GET /rides/{id} answers again.
  bool _stale = false;

  Json get ride => widget.ride;
  int get _max => max(1, min(ride['seats_left'] as int, 6));

  @override
  void didUpdateWidget(_RideDetail old) {
    super.didUpdateWidget(old);
    if (!identical(old.ride, widget.ride)) _stale = false;
    if (_seats > _max) {
      // ride reloaded with fewer seats left
      _seats = _max;
      _key = const Uuid().v4();
    }
  }

  /// Opens [location], then reloads the ride (my_booking, seats_left and exact points may have changed).
  Future<void> _visit(String location) async {
    await context.push(location);
    if (!mounted) return;
    setState(() => _stale = true);
    ref.invalidate(rideProvider(ride['id'] as String));
  }

  /// Fee on: the pay step for an awaiting_payment booking. Otherwise (no checkout): the booking.
  /// Waits for the switch (GET /config) when it is still loading; missing or failed reads as off.
  Future<void> _openBooking(Json booking) async {
    final id = booking['id'] as String;
    final pay = booking['status'] == 'awaiting_payment' && await ref.read(feeEnabledProvider.future);
    if (!mounted) return;
    await _visit(pay ? '${Routes.search}/booking/$id/pay' : Routes.booking(id));
  }

  /// Fee switch (GET /config).
  bool get _feeSwitch => ref.watch(feeEnabledProvider).value ?? false;

  /// Fee switch and a fee on this ride.
  bool get _feeOn => _feeSwitch && (ride['fee_paise'] as int? ?? 0) > 0;

  Future<void> _request() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final booking = await requestSeats(ref.read(apiClientProvider), ride['id'] as String, _seats, _key);
      if (!mounted) return;
      _key = const Uuid().v4();
      await _openBooking(booking);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e is ApiError) _key = const Uuid().v4(); // server answered: the next tap is a new request
      setState(() => _error = bookingErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final vehicle = ride['vehicle'] as Json;
    final note = ride['note'] as String?;
    final fee = ride['fee_paise'] as int;
    final price = ride['price_paise'] as int;
    final driver = ride['driver'] as Json;
    final name = driver['name'] as String? ?? '';
    final depart = at(ride['depart_at']);
    final arrive = at(ride['arrive_at']);
    final shift = dayShift(depart, arrive);
    final km = ((ride['distance_m'] as int) / 1000).round();
    final instant = ride['booking_mode'] == 'instant';
    final origin = (ride['origin'] as Json)['name'] as String;
    final destination = (ride['destination'] as Json)['name'] as String;
    final label = t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted);
    final feeOn = _feeOn;
    // Only for the driver or a confirmed passenger, and never from a stale response.
    final pickup = _stale ? null : MeetPoint.maybe(ride['pickup']);
    final drop = _stale ? null : MeetPoint.maybe(ride['drop']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(
          title: '$origin → $destination',
          subtitle: '${rideDate(depart)} · ${rideTime(depart)} → ${rideTime(arrive)}${shift == null ? '' : ' $shift'} · $km km',
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('CAR OWNER', style: label),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          DriverAvatar(name: name),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name, style: t.titleMedium),
                                const SizedBox(height: 2),
                                Text(driver['rating_avg'] == null ? 'No ratings yet' : driverRating(driver), style: t.bodySmall),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: AppColors.paper, borderRadius: BorderRadius.circular(12)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${vehicle['make']} ${vehicle['model']} · ${vehicle['color']}', style: t.titleSmall),
                            if (vehicle['plate'] != null) ...[
                              const SizedBox(height: 2),
                              Text('${vehicle['plate']}', style: t.bodySmall),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('ROUTE', style: label),
                      const SizedBox(height: 12),
                      TripMap(
                        // A stale response may hold the full line, whose ends are the exact spots.
                        polyline: _stale ? null : ride['route_polyline'] as String?,
                        origin: geoOf(ride['origin']),
                        destination: geoOf(ride['destination']),
                        pickup: pickup,
                        drop: drop,
                        height: 180,
                      ),
                      const SizedBox(height: 14),
                      RouteTimeline(ride: ride),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(pickup == null ? Icons.lock_outline : Icons.place_outlined, size: 16, color: AppColors.muted),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              pickup == null
                                  ? 'The exact spot unlocks after your seat is confirmed.'
                                  : 'Pickup: ${pickup.name}',
                              style: t.bodySmall?.copyWith(color: AppColors.muted),
                            ),
                          ),
                        ],
                      ),
                      if (note != null && note.isNotEmpty) ...[
                        const Divider(height: 28),
                        Text('NOTE FROM THE DRIVER', style: label),
                        const SizedBox(height: 6),
                        Text(note, style: t.bodyMedium),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: instant ? AppColors.accentSoft.withValues(alpha: 0.22) : AppColors.lineSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(instant ? Icons.bolt : Icons.how_to_reg_outlined, size: 18, color: AppColors.brandDark),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(modeLabel(ride), style: t.titleSmall?.copyWith(color: AppColors.brandDark)),
                          const SizedBox(height: 2),
                          Text(
                            switch ((instant, feeOn)) {
                              (true, true) => 'Your seat is confirmed as soon as you pay the booking fee.',
                              (false, true) => 'You pay the booking fee now; it is refunded if they decline.',
                              (true, false) => 'Your seat is confirmed as soon as you book. Pay the car owner directly.',
                              (false, false) => 'The car owner accepts or declines your request. Pay them directly.',
                            },
                            style: t.bodySmall?.copyWith(color: AppColors.ink),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('SEATS', style: label),
                            const SizedBox(height: 4),
                            Text('${ride['seats_left']} of ${ride['seats_total']} left · ${rupees(price)} each', style: t.bodySmall),
                          ],
                        ),
                      ),
                      if (_bookable && _max > 1)
                        SeatStepper(
                          value: _seats,
                          max: _max,
                          bare: true,
                          onChanged: (v) => setState(() {
                            _seats = v;
                            _key = const Uuid().v4();
                          }),
                        )
                      else if (_bookable)
                        Padding(padding: const EdgeInsets.only(right: 4), child: Text('1 seat', style: t.titleMedium)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.paddingOf(context).bottom),
          decoration: const BoxDecoration(
            color: AppColors.card,
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: _action(t, price, feeOn ? fee : 0),
        ),
      ],
    );
  }

  bool get _mineLive => _liveBooking.contains((ride['my_booking'] as Json?)?['status']);

  /// Past the booking cutoff. The server's bookable_until decides; the local 5 h rule covers APIs without it.
  bool get _closed => ride['bookable_until'] != null
      ? !DateTime.now().isBefore(at(ride['bookable_until']))
      : !bookingOpen(ride['booking_mode'] as String, at(ride['depart_at']));

  bool get _bookable =>
      ride['is_driver'] != true &&
      !_mineLive &&
      (ride['booking_open'] as bool? ?? ((ride['seats_left'] as int) >= 1 && ride['status'] == 'scheduled' && !_closed));

  Widget _action(TextTheme t, int price, int fee) {
    Widget note(String text) => Row(
          children: [
            const Icon(Icons.info_outline, size: 18, color: AppColors.muted),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: t.bodyMedium?.copyWith(color: AppColors.muted))),
          ],
        );
    if (ride['is_driver'] == true) return note("This is your ride. Passengers' requests show under Your rides.");
    if (_mineLive) {
      final mine = ride['my_booking'] as Json;
      final pay = mine['status'] == 'awaiting_payment' && _feeSwitch;
      return FilledButton(
        onPressed: () => _openBooking(mine),
        child: Text(pay ? 'Continue to payment' : 'View booking'),
      );
    }
    if (!_bookable) {
      return note(_closed && ride['booking_mode'] != 'instant'
          ? 'Requests close 5 hours before departure, so this ride is no longer taking them.'
          : 'This ride is not taking bookings.');
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(_error!, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
          ),
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(rupees(price * _seats), style: t.headlineSmall),
                if (fee > 0) Text('+ ${rupees(fee * _seats)} fee now', style: t.bodySmall),
              ],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : _request,
                child: Text(ride['booking_mode'] == 'instant' ? 'Book ${_seatsText()}' : 'Request ${_seatsText()}'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _seatsText() => _seats == 1 ? '1 seat' : '$_seats seats';
}
