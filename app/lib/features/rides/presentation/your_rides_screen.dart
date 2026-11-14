import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../search/presentation/ride_card.dart' show DriverAvatar, RouteMarkers;
import '../data/rides_repo.dart';
import 'widgets.dart';

/// `/rides`: rides you drive and seats you booked, upcoming then past.
class YourRidesScreen extends StatelessWidget {
  const YourRidesScreen({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const InkHeader(title: 'Your rides', subtitle: 'Seats you booked and rides you drive'),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: AppColors.lineSoft, borderRadius: BorderRadius.circular(12)),
                  child: TabBar(
                    indicatorSize: TabBarIndicatorSize.tab,
                    dividerColor: Colors.transparent,
                    labelColor: AppColors.ink,
                    unselectedLabelColor: AppColors.muted,
                    labelStyle: Theme.of(context).textTheme.titleSmall,
                    indicator: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: AppColors.line),
                    ),
                    tabs: const [Tab(text: 'As passenger'), Tab(text: 'As driver')],
                  ),
                ),
              ),
              const Expanded(child: TabBarView(children: [_PassengerTab(), _DriverTab()])),
            ],
          ),
        ),
      );
}

class _DriverTab extends ConsumerWidget {
  const _DriverTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget section(String tab) => asyncBody(
          ref.watch(myRidesProvider(tab)),
          () => ref.invalidate(myRidesProvider(tab)),
          (rides) => Column(children: [
            for (final r in rides)
              _Tile(
                when: r.departAt,
                from: r.from,
                to: r.to,
                footer: '${r.seatsTotal - r.seatsLeft}/${r.seatsTotal} seats booked',
                trailing: '${rupees(r.pricePaise)} / seat',
                status: rideStatusLabel[r.status] ?? r.status,
                onTap: () => context.push(Routes.myRide(r.id)),
              ),
            if (rides.isEmpty) _Empty(tab == 'upcoming' ? 'No rides coming up. Publish one from the Publish tab.' : 'No past rides yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myRidesProvider),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const _Heading('UPCOMING'),
        section('upcoming'),
        const _Heading('PAST'),
        section('past'),
      ]),
    );
  }
}

class _PassengerTab extends ConsumerWidget {
  const _PassengerTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget section(String tab) => asyncBody(
          ref.watch(myBookingsProvider(tab)),
          () => ref.invalidate(myBookingsProvider(tab)),
          (bookings) => Column(children: [
            for (final b in bookings)
              _Tile(
                when: b.ride.departAt,
                from: b.ride.from,
                to: b.ride.to,
                driver: b.ride.driverName,
                footer: '${b.ride.driverName} · ${b.seats} seat${b.seats == 1 ? '' : 's'}',
                trailing: rupees(b.seatPricePaise * b.seats),
                status: bookingStatusLabel[b.status] ?? b.status,
                onTap: () => context.push(Routes.booking(b.id)),
              ),
            if (bookings.isEmpty) _Empty(tab == 'upcoming' ? 'No trips booked. Find a ride from the Search tab.' : 'No past trips yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myBookingsProvider),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const _Heading('UPCOMING'),
        section('upcoming'),
        const _Heading('PAST'),
        section('past'),
      ]),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 10),
        child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
      );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.line),
        ),
        child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
      );
}

/// Date and status, the route with markers, then who/seats and the money line.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.when,
    required this.from,
    required this.to,
    required this.footer,
    required this.trailing,
    required this.status,
    required this.onTap,
    this.driver,
  });
  final DateTime when;
  final String from;
  final String to;
  final String? driver;
  final String footer;
  final String trailing;
  final String status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(rideDateTime(when), style: t.titleSmall)),
                StatusChip(status),
              ]),
              const SizedBox(height: 14),
              Row(children: [
                const RouteMarkers(gap: 18),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(from, style: t.titleMedium),
                    const SizedBox(height: 10),
                    Text(to, style: t.titleMedium),
                  ]),
                ),
              ]),
              const Divider(height: 28),
              Row(children: [
                if (driver != null) ...[DriverAvatar(name: driver!, radius: 13), const SizedBox(width: 8)],
                Expanded(child: Text(footer, style: t.bodyMedium)),
                Text(trailing, style: t.titleSmall),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
