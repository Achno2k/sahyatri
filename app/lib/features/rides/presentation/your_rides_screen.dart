import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../data/rides_repo.dart';
import 'widgets.dart';

/// `/rides`: rides you drive and seats you booked, upcoming then past.
class YourRidesScreen extends StatelessWidget {
  const YourRidesScreen({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Your rides'),
            bottom: const TabBar(tabs: [Tab(text: 'As passenger'), Tab(text: 'As driver')]),
          ),
          body: const TabBarView(children: [_PassengerTab(), _DriverTab()]),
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
                title: '${r.from} → ${r.to}',
                subtitle: '${rideDateTime(r.departAt)} · ${r.seatsTotal - r.seatsLeft}/${r.seatsTotal} seats booked',
                status: rideStatusLabel[r.status] ?? r.status,
                onTap: () => context.push(Routes.myRide(r.id)),
              ),
            if (rides.isEmpty) const _Empty('Nothing here yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myRidesProvider),
      child: ListView(padding: const EdgeInsets.all(14), children: [
        const _Heading('Upcoming'),
        section('upcoming'),
        const _Heading('Past'),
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
                title: '${b.ride.from} → ${b.ride.to}',
                subtitle: '${rideDateTime(b.ride.departAt)} · ${b.seats} seat${b.seats == 1 ? '' : 's'} · ${b.ride.driverName}',
                status: bookingStatusLabel[b.status] ?? b.status,
                onTap: () => context.push(Routes.booking(b.id)),
              ),
            if (bookings.isEmpty) const _Empty('Nothing here yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myBookingsProvider),
      child: ListView(padding: const EdgeInsets.all(14), children: [
        const _Heading('Upcoming'),
        section('upcoming'),
        const _Heading('Past'),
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
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: AppColors.muted)),
      );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(8),
        child: Text(text, style: Theme.of(context).textTheme.bodySmall),
      );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.title, required this.subtitle, required this.status, required this.onTap});
  final String title;
  final String subtitle;
  final String status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          child: ListTile(
            title: Text(title),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(subtitle),
                const SizedBox(height: 6),
                StatusChip(status),
              ]),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: onTap,
          ),
        ),
      );
}
