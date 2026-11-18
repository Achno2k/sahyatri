import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../search/presentation/ride_card.dart' show DriverAvatar, RouteTimeline;
import '../../trip/data/trip_models.dart' show TripPhase;
import '../data/rides_repo.dart';
import 'widgets.dart';

/// `/rides`: rides you drive and seats you booked, upcoming, past, then cancelled.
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
                  padding: const EdgeInsets.all(2),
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
                    tabs: const [Tab(height: 48, text: 'As passenger'), Tab(height: 48, text: 'As driver')],
                  ),
                ),
              ),
              const Expanded(child: TabBarView(children: [_PassengerTab(), _DriverTab()])),
              const _OpenDriverTabForDrivers(),
            ],
          ),
        ),
      );
}

/// Opens on "As driver" when the user has upcoming rides to drive and no upcoming bookings (QA-12). Decides once.
class _OpenDriverTabForDrivers extends ConsumerStatefulWidget {
  const _OpenDriverTabForDrivers();

  @override
  ConsumerState<_OpenDriverTabForDrivers> createState() => _OpenDriverTabForDriversState();
}

class _OpenDriverTabForDriversState extends ConsumerState<_OpenDriverTabForDrivers> {
  bool _decided = false;

  @override
  Widget build(BuildContext context) {
    if (_decided) return const SizedBox.shrink();
    final bookings = ref.watch(myBookingsProvider('upcoming')).valueOrNull;
    final rides = ref.watch(myRidesProvider('upcoming')).valueOrNull;
    if (bookings != null && rides != null) {
      _decided = true;
      if (bookings.isEmpty && rides.isNotEmpty) {
        final tabs = DefaultTabController.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) => tabs.index = 1);
      }
    }
    return const SizedBox.shrink();
  }
}

class _DriverTab extends ConsumerWidget {
  const _DriverTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget section(String tab) => asyncBody(
          ref.watch(myRidesProvider(tab)),
          () => ref.invalidate(myRidesProvider(tab)),
          (rides) => Column(children: [
            if (tab == 'cancelled' && rides.isNotEmpty) const _Heading('CANCELLED'),
            for (final r in rides)
              _Tile(
                ride: r,
                footer: _driverFooter(r),
                trailing: _booked(r) > 0 ? '${rupees(r.pricePaise * _booked(r))} to collect' : '${rupees(r.pricePaise)} / seat',
                status: r.status,
                onTap: () => context.push(_live(r) ? Routes.ownerTrip(r.id) : Routes.myRide(r.id)),
              ),
            if (rides.isEmpty && tab == 'upcoming') _Empty('No rides coming up.', action: 'Publish a ride', to: Routes.publish),
            if (rides.isEmpty && tab == 'past') const _Empty('No past rides yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myRidesProvider),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const _Heading('UPCOMING'),
        section('upcoming'),
        const _Heading('PAST'),
        section('past'),
        section('cancelled'), // QA-15: own heading, only when there is something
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
            if (tab == 'cancelled' && bookings.isNotEmpty) const _Heading('CANCELLED'),
            for (final b in bookings)
              _Tile(
                ride: b.ride,
                driver: b.ride.driverName,
                footer: '${b.ride.driverName} · ${b.seats} seat${b.seats == 1 ? '' : 's'}',
                trailing: rupees(b.seatPricePaise * b.seats),
                status: b.status,
                onTap: () => context.push(Routes.booking(b.id)),
              ),
            if (bookings.isEmpty && tab == 'upcoming') _Empty('No trips booked.', action: 'Find a ride', to: Routes.search),
            if (bookings.isEmpty && tab == 'past') const _Empty('No past trips yet.'),
          ]),
        );
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(myBookingsProvider),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const _Heading('UPCOMING'),
        section('upcoming'),
        const _Heading('PAST'),
        section('past'),
        section('cancelled'), // QA-15: own heading, only when there is something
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
  const _Empty(this.text, {this.action, this.to});
  final String text;
  final String? action;
  final String? to;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(16, 18, 16, action == null ? 18 : 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.line),
        ),
        child: Column(children: [
          Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted), textAlign: TextAlign.center),
          if (action != null) TextButton(onPressed: () => context.go(to!), child: Text(action!)),
        ]),
      );
}

/// Date and status, the route with markers, then who/seats and the money line.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.ride,
    required this.footer,
    required this.trailing,
    required this.status,
    required this.onTap,
    this.driver,
  });
  final RideSummary ride;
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
                Expanded(child: Text(rideDate(ride.departAt), style: t.titleSmall)),
                StatusChip(status),
              ]),
              const SizedBox(height: 14),
              RouteTimeline(ride: ride.json),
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

/// QA-13: confirmed seats and pending requests when the API sends them, else seats taken (holds included).
int _booked(RideSummary r) => r.confirmedSeats ?? r.seatsTotal - r.seatsLeft;

/// Owner is heading or driving: the tile opens the trip screen.
bool _live(RideSummary r) => r.tripPhase == TripPhase.heading || r.tripPhase == TripPhase.inProgress;

String _driverFooter(RideSummary r) {
  if (_live(r)) return r.tripPhase == TripPhase.heading ? 'On the way to pickup · open trip' : 'Trip in progress · open trip';
  final booked = '${_booked(r)}/${r.seatsTotal} seats booked';
  final pending = r.pendingRequests ?? 0;
  return pending > 0 ? '$booked · $pending pending' : booked;
}
