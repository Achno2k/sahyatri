import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../inbox/data/chat_repository.dart';
import '../../profile/presentation/profile_screen.dart' show SectionLabel, confirm;
import '../../trip/data/trip_repo.dart' show TripPhase, feeEnabledProvider, tripChangesProvider;
import '../../trip/presentation/owner_tracking.dart';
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

  /// Opens the chat with this passenger (IOS-05). APIs without POST /bookings/{id}/conversation answer 404;
  /// then only a chat the passenger already started can be found.
  Future<void> _message(BuildContext context, WidgetRef ref, Booking b) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String m) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
    final repo = ref.read(chatRepoProvider);
    try {
      Conversation? chat;
      try {
        chat = await repo.openForBooking(b.id);
      } on ApiError catch (e) {
        if (e.status != 404) rethrow;
        chat = (await repo.list()).where((c) => c.ride.id == id && c.passenger.id == b.passengerId).firstOrNull;
      }
      if (!context.mounted) return;
      if (chat == null) return say("${b.passengerName} hasn't messaged yet. Their chat appears in Inbox when they do.");
      await context.push(Routes.conversation(chat.id), extra: chat);
    } on ApiException catch (e) {
      say(e is ApiError && e.code == 'rate_limited' ? 'You have started too many new chats today. Try again tomorrow.' : e.message);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(ridesRepoProvider);
    // The ride is over: stop sharing location even though the trip screen is closed.
    final tracking = ref.read(ownerTrackingProvider);
    void stopTracking() => unawaited(tracking.stop(id));
    // Trip phase changes (heading, start, end, cancel, auto-complete) and /ws reconnects.
    ref.listen(tripChangesProvider(id), (_, _) => _refresh(ref));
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
                  StatusChip(ride.status),
                ]),
              ),
            ),
            if (open) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => context.push(Routes.ownerTrip(id)),
                icon: const Icon(Icons.navigation_outlined),
                label: Text(switch (ride.tripPhase) {
                  TripPhase.heading => 'Open trip · on the way',
                  TripPhase.inProgress => 'Open trip · in progress',
                  _ => 'Open trip',
                }),
              ),
            ],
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
                    onMessage: () => _message(context, ref, b),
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
                  onPressed: () => act(() async {
                    await repo.completeRideDev(id);
                    stopTracking();
                  }),
                  child: const Text('Mark completed (test)'),
                ),
                const SizedBox(height: 10),
              ],
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                onPressed: () async {
                  final fee = await ref.read(feeEnabledProvider.future);
                  if (!context.mounted) return;
                  final ok = await confirm(
                    context,
                    title: 'Cancel this ride?',
                    body: fee
                        ? 'Every passenger gets a full refund of their booking fee.'
                        : 'Passengers will be told and their seats released.',
                    action: 'Cancel ride',
                    cancel: 'Keep ride',
                  );
                  if (ok) {
                    await act(() async {
                      await repo.cancelRide(id);
                      stopTracking();
                    });
                  }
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
  const _BookingCard({required this.booking, required this.onAccept, required this.onDecline, required this.onMessage, required this.onRate});
  final Booking booking;
  final VoidCallback onMessage;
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
              StatusChip(b.status),
            ]),
            if (b.status == 'pending_approval') ...[
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: onDecline, child: const Text('Decline'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: onAccept, child: const Text('Accept'))),
              ]),
            ],
            if (b.status == 'pending_approval' || b.status == 'confirmed') ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: onMessage,
                icon: const Icon(Icons.chat_bubble_outline, size: 18),
                label: Text('Message ${b.passengerName.split(' ').first}'),
              ),
            ],
            if (b.canRate) ...[
              const SizedBox(height: 10),
              OutlinedButton(onPressed: onRate, child: Text('Rate ${b.passengerName}')),
            ] else if (b.myStars != null) ...[
              const SizedBox(height: 10),
              Text('You rated ${b.myStars} ★', style: t.bodyMedium?.copyWith(color: AppColors.muted)),
            ],
          ]),
        ),
      ),
    );
  }
}
