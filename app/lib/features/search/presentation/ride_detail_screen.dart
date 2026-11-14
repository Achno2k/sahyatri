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
    return Scaffold(
      appBar: AppBar(title: const Text('Ride')),
      body: ref.watch(rideProvider(rideId)).when(
            data: (ride) => _RideDetail(ride: ride, initialSeats: seats),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(e is ApiException ? bookingErrorText(e) : 'Something went wrong'),
                  TextButton(onPressed: () => ref.invalidate(rideProvider(rideId)), child: const Text('Try again')),
                ],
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

  Json get ride => widget.ride;
  int get _max => max(1, min(ride['seats_left'] as int, 6));

  @override
  void didUpdateWidget(_RideDetail old) {
    super.didUpdateWidget(old);
    if (_seats > _max) {
      // ride reloaded with fewer seats left
      _seats = _max;
      _key = const Uuid().v4();
    }
  }

  Future<void> _openPay(String bookingId) async {
    await context.push('${Routes.search}/booking/$bookingId/pay');
    ref.invalidate(rideProvider(ride['id'] as String)); // my_booking / seats_left may have changed
  }

  Future<void> _request() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final booking = await requestSeats(ref.read(apiClientProvider), ride['id'] as String, _seats, _key);
      if (!mounted) return;
      _key = const Uuid().v4();
      await _openPay(booking['id'] as String);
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              RideCard(ride: ride),
              const SizedBox(height: 16),
              _Line('Car', '${vehicle['color']} ${vehicle['make']} ${vehicle['model']}'
                  '${vehicle['plate'] == null ? '' : ' · ${vehicle['plate']}'}'),
              _Line('Leaves', rideDateTime(at(ride['depart_at']))),
              _Line('Arrives', rideDateTime(at(ride['arrive_at']))),
              _Line('Distance', '${((ride['distance_m'] as int) / 1000).round()} km'),
              if (note != null && note.isNotEmpty) _Line('Note from the driver', note),
              const SizedBox(height: 8),
              Text(
                ride['booking_mode'] == 'instant'
                    ? 'Instant booking: your seat is confirmed as soon as you pay the booking fee.'
                    : 'The driver approves each request. You pay the booking fee now; it is refunded if they decline.',
                style: t.bodySmall,
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          decoration: const BoxDecoration(
            color: AppColors.card,
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          child: _action(t, price, fee),
        ),
      ],
    );
  }

  Widget _action(TextTheme t, int price, int fee) {
    if (ride['is_driver'] == true) {
      return Text("This is your ride. Passengers' requests show under Your rides.", style: t.bodyMedium);
    }
    final mine = ride['my_booking'] as Json?;
    if (mine != null && _liveBooking.contains(mine['status'])) {
      final id = mine['id'] as String;
      return mine['status'] == 'awaiting_payment'
          ? FilledButton(onPressed: () => _openPay(id), child: const Text('Continue to payment'))
          : FilledButton(onPressed: () => context.push(Routes.booking(id)), child: const Text('View booking'));
    }
    if ((ride['seats_left'] as int) < 1 || ride['status'] != 'scheduled') {
      return Text('This ride is not taking bookings.', style: t.bodyMedium);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SeatStepper(
              value: _seats,
              max: _max,
              onChanged: (v) => setState(() {
                _seats = v;
                _key = const Uuid().v4();
              }),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('Pay now ${rupees(fee * _seats)}', style: t.titleMedium),
                  Text('${rupees(price * _seats)} to the driver after the ride', style: t.bodySmall),
                ],
              ),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
          ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : _request,
          child: Text(ride['booking_mode'] == 'instant' ? 'Book ${_seatsText()}' : 'Request ${_seatsText()}'),
        ),
      ],
    );
  }

  String _seatsText() => _seats == 1 ? '1 seat' : '$_seats seats';
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 110, child: Text(label, style: t.bodySmall)),
          Expanded(child: Text(value, style: t.bodyMedium)),
        ],
      ),
    );
  }
}
