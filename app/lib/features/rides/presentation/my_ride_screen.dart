import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/theme.dart';
import '../../profile/presentation/profile_screen.dart' show SectionLabel, confirm;
import '../data/rides_repo.dart';
import 'widgets.dart';

/// Routes.myRide(id): the driver's ride with its booking requests.
class MyRideScreen extends ConsumerWidget {
  const MyRideScreen({super.key, required this.id});
  final String id;

  void _refresh(WidgetRef ref) {
    ref.invalidate(rideProvider(id));
    ref.invalidate(rideBookingsProvider(id));
    ref.invalidate(myRidesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(ridesRepoProvider);
    Future<void> act(Future<void> Function() call) async {
      if (await runAction(context, call)) _refresh(ref);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Your ride')),
      body: asyncBody(ref.watch(rideProvider(id)), () => _refresh(ref), (ride) {
        final open = ride.status == 'scheduled' || ride.status == 'in_progress';
        return RefreshIndicator(
          onRefresh: () async => _refresh(ref),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  RideHeader(ride: ride, extra: ride.vehicle),
                  const SizedBox(height: 8),
                  Text(
                    '${rupees(ride.pricePaise)} per seat · ${ride.seatsLeft} of ${ride.seatsTotal} seats left · '
                    '${ride.bookingMode == 'instant' ? 'Instant booking' : 'You approve requests'}',
                  ),
                  if (ride.note != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(ride.note!)),
                  const SizedBox(height: 8),
                  StatusChip(rideStatusLabel[ride.status] ?? ride.status),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            const SectionLabel('PASSENGERS'),
            const SizedBox(height: 8),
            asyncBody(
              ref.watch(rideBookingsProvider(id)),
              () => ref.invalidate(rideBookingsProvider(id)),
              (bookings) => Column(children: [
                if (bookings.isEmpty) const Text('No requests yet.'),
                for (final b in bookings)
                  _BookingCard(
                    booking: b,
                    onAccept: () => act(() => repo.accept(b.id)),
                    onDecline: () => act(() => repo.decline(b.id)),
                    onRate: () async {
                      if (await showRatingSheet(context, bookingId: b.id, who: b.passengerName)) _refresh(ref);
                    },
                  ),
              ]),
            ),
            if (open) ...[
              const SizedBox(height: 20),
              if (!kReleaseMode) ...[
                OutlinedButton(
                  onPressed: () => act(() => repo.completeRideDev(id)),
                  child: const Text('Mark completed (test)'),
                ),
                const SizedBox(height: 10),
              ],
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                onPressed: () async {
                  final ok = await confirm(
                    context,
                    title: 'Cancel this ride?',
                    body: 'Every passenger gets a full refund of their booking fee.',
                    action: 'Cancel ride',
                    cancel: 'Keep ride',
                  );
                  if (ok) await act(() => repo.cancelRide(id));
                },
                child: const Text('Cancel ride'),
              ),
            ],
          ]),
        );
      }),
    );
  }
}

class _BookingCard extends StatelessWidget {
  const _BookingCard({required this.booking, required this.onAccept, required this.onDecline, required this.onRate});
  final Booking booking;
  final VoidCallback onAccept;
  final VoidCallback onDecline;
  final VoidCallback onRate;

  @override
  Widget build(BuildContext context) {
    final b = booking;
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${b.passengerName} · ${b.seats} seat${b.seats == 1 ? '' : 's'}', style: t.titleSmall)),
              StatusChip(bookingStatusLabel[b.status] ?? b.status),
            ]),
            if (b.status == 'pending_approval') ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: onDecline, child: const Text('Decline'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: onAccept, child: const Text('Accept'))),
              ]),
            ],
            if (b.canRate) ...[
              const SizedBox(height: 10),
              OutlinedButton(onPressed: onRate, child: Text('Rate ${b.passengerName}')),
            ],
          ]),
        ),
      ),
    );
  }
}
