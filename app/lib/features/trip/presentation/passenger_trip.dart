import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/routes.dart';
import '../../../core/theme.dart';

import '../../../core/widgets/ink_header.dart';
import '../../rides/data/rides_repo.dart';
import '../../rides/presentation/widgets.dart' show asyncBody;
import '../data/trip_repo.dart';

/// Loads a passenger's booking, then its ride's live snapshot (kept current over /ws).
/// Shows no trip (no exact points) unless the booking is confirmed or completed and the live
/// snapshot is still allowed; on cancel or refused access it refreshes the booking.
class PassengerTripLoader extends ConsumerWidget {
  const PassengerTripLoader({super.key, required this.bookingId, required this.title, required this.builder});

  final String bookingId;
  final String title;
  final Widget Function(BuildContext context, Booking booking, LiveSnapshot live) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget plain(Widget child) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(title: title),
        Expanded(child: child),
      ],
    );
    final booking = ref.watch(bookingProvider(bookingId));
    return Scaffold(
      body: switch (booking) {
        AsyncData(:final value) => _Live(booking: value, plain: plain, builder: builder),
        _ => plain(asyncBody(booking, () => ref.invalidate(bookingProvider(bookingId)), (_) => const SizedBox())),
      },
    );
  }
}

const _tracked = {'confirmed', 'completed'};

class _Live extends ConsumerWidget {
  const _Live({required this.booking, required this.plain, required this.builder});
  final Booking booking;
  final Widget Function(Widget) plain;
  final Widget Function(BuildContext, Booking, LiveSnapshot) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = liveTripProvider(booking.ride.id);
    ref.listen(provider, (_, next) {
      if (next.error is! TripUnavailable) return;
      ref.invalidate(bookingProvider(booking.id));
      ref.invalidate(myBookingsProvider);
    });
    final live = ref.watch(provider);
    final lost = live.error is TripUnavailable;
    if (lost || !_tracked.contains(booking.status)) {
      final cancelled = booking.status == 'cancelled' || (lost && (live.error as TripUnavailable).cancelled);
      return plain(_NoTrip(bookingId: booking.id, cancelled: cancelled));
    }
    return switch (live) {
      AsyncValue(:final value?) => builder(context, booking, value),
      _ => plain(asyncBody(live, () => ref.invalidate(provider), (_) => const SizedBox())),
    };
  }
}

/// The trip can't be followed any more (cancelled, or the booking lost access).
class _NoTrip extends StatelessWidget {
  const _NoTrip({required this.bookingId, required this.cancelled});
  final String bookingId;
  final bool cancelled;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.location_off_outlined, size: 32, color: AppColors.muted),
          const SizedBox(height: 12),
          Text(cancelled ? 'This ride was cancelled.' : "Live tracking isn't available for this booking.", textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: () => context.go(Routes.booking(bookingId)), child: const Text('View booking')),
        ],
      ),
    ),
  );
}
