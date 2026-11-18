import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/ink_header.dart';
import '../../rides/data/rides_repo.dart';
import '../../rides/presentation/widgets.dart' show asyncBody;
import '../data/trip_repo.dart';

/// Loads a passenger's booking, then its ride's live snapshot (kept current over /ws).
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

class _Live extends ConsumerWidget {
  const _Live({required this.booking, required this.plain, required this.builder});
  final Booking booking;
  final Widget Function(Widget) plain;
  final Widget Function(BuildContext, Booking, LiveSnapshot) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(liveTripProvider(booking.ride.id));
    return switch (live) {
      AsyncValue(:final value?) => builder(context, booking, value),
      _ => plain(asyncBody(live, () => ref.invalidate(liveTripProvider(booking.ride.id)), (_) => const SizedBox())),
    };
  }
}
