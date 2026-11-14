import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../profile/presentation/profile_screen.dart' show confirm;
import '../data/rides_repo.dart';
import 'widgets.dart';

/// Routes.booking(id): the passenger's booking.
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
    return Scaffold(
      appBar: AppBar(title: const Text('Your booking')),
      body: asyncBody(ref.watch(bookingProvider(id)), () => _refresh(ref), (b) {
        return RefreshIndicator(
          onRefresh: () async => _refresh(ref),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  RideHeader(ride: b.ride, extra: '${b.ride.driverName} · ${b.ride.vehicle}'),
                  const SizedBox(height: 10),
                  StatusChip(b.status),
                  const SizedBox(height: 10),
                  Text('${b.seats} seat${b.seats == 1 ? '' : 's'} · ${rupees(b.seatPricePaise)} per seat, paid to the driver'),
                  Text('Booking fee paid in app: ${rupees(b.feeTotalPaise)}'),
                  if (b.refundPaise != null) Text('Refund: ${rupees(b.refundPaise!)}', style: t.bodyMedium?.copyWith(color: AppColors.success)),
                ]),
              ),
            ),
            const SizedBox(height: 16),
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
              Text('You rated ${b.myStars} ★', textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: AppColors.muted)),
            ],
            if (b.isLive) ...[
              const SizedBox(height: 10),
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                onPressed: () async {
                  final ok = await confirm(
                    context,
                    title: 'Cancel this booking?',
                    body: 'Full refund of the booking fee 5 hours or more before departure; 50% after that for confirmed seats.',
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
          ]),
        );
      }),
    );
  }
}
