import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../profile/presentation/profile_screen.dart' show confirm;
import '../../trip/data/trip_repo.dart' show MeetPoint, TripPhase, feeEnabledProvider, tripChangesProvider;
import '../../trip/presentation/trip_map.dart';
import '../../trip/presentation/widgets.dart';
import '../data/rides_repo.dart';
import 'widgets.dart';

/// Routes.booking(id): the passenger's booking. Once confirmed: exact pickup spot, Open in Maps,
/// Track owner while the owner is heading, live trip once started (follows /ws phase changes).
/// Fee and refund lines only while the fee switch (GET /config) is on.
class BookingScreen extends ConsumerWidget {
  const BookingScreen({super.key, required this.id});
  final String id;

  void _refresh(WidgetRef ref) {
    ref.invalidate(bookingProvider(id));
    ref.invalidate(myBookingsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final booking = ref.watch(bookingProvider(id));
    final feeOn = ref.watch(feeEnabledProvider).value ?? false;
    // While confirmed, follow the ride's trip phase on /ws (Track owner, Follow live trip).
    final b0 = booking.valueOrNull;
    final rideId = b0?.status == 'confirmed' ? b0!.ride.id : null;
    if (rideId != null) ref.listen(tripChangesProvider(rideId), (_, _) => _refresh(ref));
    return Scaffold(
      appBar: AppBar(title: const Text('Your booking')),
      body: asyncBody(booking, () => _refresh(ref), (b) {
        // Not while reloading: the old answer may be a booking that has since been cancelled.
        final exact = !booking.isLoading && b.pickup != null && (b.status == 'confirmed' || b.status == 'completed');
        final phase = b.ride.tripPhase;
        final owner = b.ride.driverName;
        return RefreshIndicator(
          onRefresh: () async => _refresh(ref),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RideHeader(ride: b.ride, extra: '${b.ride.driverName} · ${b.ride.vehicle}'),
                      const SizedBox(height: 10),
                      StatusChip(b.status),
                      const SizedBox(height: 10),
                      Text('${b.seats} seat${b.seats == 1 ? '' : 's'} · ${rupees(b.seatPricePaise)} per seat, paid to the driver'),
                      if (feeOn && b.feePaid) Text('Booking fee paid in app: ${rupees(b.feeTotalPaise)}'),
                      if (feeOn && b.refundPaise != null)
                        Text('Refund: ${rupees(b.refundPaise!)}', style: t.bodyMedium?.copyWith(color: AppColors.success)),
                    ],
                  ),
                ),
              ),
              if (exact) ...[
                const SizedBox(height: 12),
                _Spots(pickup: b.pickup!, drop: b.drop),
              ] else if (b.status == 'pending_approval') ...[
                const SizedBox(height: 12),
                const LockNote('The exact spot unlocks after your seat is confirmed.'),
              ],
              if (b.status == 'confirmed') ...[
                const SizedBox(height: 16),
                switch (phase) {
                  TripPhase.heading => FilledButton.icon(
                    onPressed: () => context.push(Routes.pickup(id)),
                    icon: const Icon(Icons.near_me_outlined),
                    label: const Text('Track owner'),
                  ),
                  TripPhase.inProgress => FilledButton.icon(
                    onPressed: () => context.push(Routes.liveTrip(id)),
                    icon: const Icon(Icons.route_outlined),
                    label: const Text('Follow live trip'),
                  ),
                  _ => Text(
                    'You can track $owner here once they are on the way to the pickup.',
                    textAlign: TextAlign.center,
                    style: t.bodySmall?.copyWith(color: AppColors.muted),
                  ),
                },
              ],
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => context.push(Routes.chatForRide(b.ride.id)),
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('Message driver'),
              ),
              if (b.canRate) ...[
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: () async {
                    if (await showRatingSheet(context, bookingId: b.id, who: b.ride.driverName)) _refresh(ref);
                  },
                  child: Text('Rate ${b.ride.driverName}'),
                ),
              ] else if (b.myStars != null) ...[
                const SizedBox(height: 12),
                Text(
                  'You rated ${b.myStars} ★',
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: AppColors.muted),
                ),
              ],
              if (b.isLive && phase != TripPhase.inProgress) ...[
                const SizedBox(height: 10),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Cancel this booking?',
                      body: feeOn && b.feePaid
                          ? 'Full refund of the booking fee 5 hours or more before departure; 50% after that for confirmed seats.'
                          : 'Your seat will be released and $owner will be told.',
                      action: 'Cancel booking',
                      cancel: 'Keep booking',
                    );
                    if (ok && context.mounted && await runAction(context, () => ref.read(ridesRepoProvider).cancelBooking(id))) {
                      _refresh(ref);
                    }
                  },
                  child: const Text('Cancel booking'),
                ),
              ],
            ],
          ),
        );
      }),
    );
  }
}

/// Exact pickup (and drop) with a small map and Open in Maps.
class _Spots extends StatelessWidget {
  const _Spots({required this.pickup, this.drop});
  final MeetPoint pickup;
  final MeetPoint? drop;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final label = t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('PICKUP SPOT', style: label),
            const SizedBox(height: 10),
            TripMap(polyline: null, pickup: pickup, drop: drop, height: 160),
            const SizedBox(height: 12),
            Text(pickup.name, style: t.titleMedium),
            if (pickup.address.isNotEmpty) Text(pickup.address, style: t.bodySmall),
            if (pickup.note != null && pickup.note!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('“${pickup.note}”', style: t.bodySmall?.copyWith(color: AppColors.muted)),
            ],
            const SizedBox(height: 8),
            OpenInMapsButton(point: pickup),
            if (drop != null) ...[
              const Divider(height: 24),
              Text('DROP', style: label),
              const SizedBox(height: 6),
              Text(drop!.name, style: t.titleSmall),
              if (drop!.address.isNotEmpty) Text(drop!.address, style: t.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}
