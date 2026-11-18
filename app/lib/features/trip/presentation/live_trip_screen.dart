import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../rides/data/rides_repo.dart';
import '../data/trip_models.dart';
import 'passenger_trip.dart';
import 'trip_map.dart';
import 'widgets.dart';

/// Routes.liveTrip(bookingId): route, car and arrival time, live over /ws `ride_location`.
/// Goes to Arrived when the owner ends the trip.
class LiveTripScreen extends StatelessWidget {
  const LiveTripScreen({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context) => PassengerTripLoader(
    bookingId: bookingId,
    title: 'Live trip',
    builder: (_, b, live) => _Live(booking: b, live: live),
  );
}

class _Live extends ConsumerStatefulWidget {
  const _Live({required this.booking, required this.live});
  final Booking booking;
  final LiveSnapshot live;

  @override
  ConsumerState<_Live> createState() => _LiveState();
}

class _LiveState extends ConsumerState<_Live> {
  bool _left = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
  }

  @override
  void didUpdateWidget(_Live old) {
    super.didUpdateWidget(old);
    if (old.live.phase != widget.live.phase) WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
  }

  void _followPhase() {
    if (!mounted || _left || widget.live.phase != TripPhase.completed) return;
    _left = true;
    ref.invalidate(bookingProvider(widget.booking.id)); // now completed, can_rate
    ref.invalidate(myBookingsProvider);
    context.pushReplacement(Routes.arrived(widget.booking.id));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = widget.booking;
    final live = widget.live;
    final car = live.latestPoint?.geo;
    final eta = live.etaTo == 'drop' ? live.etaS : null;
    final arrival = eta == null ? null : DateTime.now().add(Duration(seconds: eta));
    final started = live.phase == TripPhase.inProgress;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(
          title: '${live.originName} → ${live.destinationName}',
          subtitle: started ? 'Live · on route with ${b.ride.driverName}' : 'Waiting for ${b.ride.driverName} to start the trip',
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              TripMap(
                polyline: live.polyline,
                origin: live.origin.geo,
                destination: live.destination.geo,
                pickup: live.pickup,
                drop: live.drop,
                car: car,
                height: 300,
                follow: car,
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('ARRIVAL', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
                            const SizedBox(height: 2),
                            Text(rideTime(arrival ?? DateTime.parse(b.ride.json['arrive_at'] as String)), style: t.headlineMedium),
                            Text(eta == null ? 'planned' : 'in ${etaText(eta)}', style: t.bodySmall),
                          ],
                        ),
                      ),
                      if (live.drop != null)
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('DROP', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
                              const SizedBox(height: 2),
                              Text(live.drop!.name, style: t.titleSmall),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => context.push(Routes.chatForRide(b.ride.id)),
                icon: const Icon(Icons.chat_bubble_outline),
                label: Text('Chat with ${b.ride.driverName}'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
