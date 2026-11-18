import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/map/geo.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../inbox/data/chat_socket.dart';
import '../../profile/presentation/profile_screen.dart' show SectionLabel, confirm;
import '../../rides/data/rides_repo.dart';
import '../../rides/presentation/widgets.dart' show asyncBody;
import '../data/trip_repo.dart';
import 'owner_tracking.dart';
import 'trip_map.dart';
import 'widgets.dart';

/// Routes.ownerTrip(rideId): the car owner drives the trip from here. "Heading to pickup" (from
/// 30 min before departure) turns on background location, "Start trip" needs a confirmed passenger,
/// "End trip" completes the ride and stops the tracker. Kept current over /ws.
class OwnerTripScreen extends ConsumerWidget {
  const OwnerTripScreen({super.key, required this.rideId});
  final String rideId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = liveTripProvider(rideId);
    // Cancelled (or no longer ours): stop sharing location. My ride refreshes itself on the event.
    ref.listen(provider, (_, next) {
      if (next.error is TripUnavailable) unawaited(ref.read(ownerTrackingProvider).stop(rideId));
    });
    final ride = ref.watch(rideProvider(rideId));
    final live = ref.watch(provider);
    void retry() {
      ref.invalidate(rideProvider(rideId));
      ref.invalidate(provider);
    }

    return Scaffold(
      body: switch ((ride, live)) {
        (_, AsyncValue(error: TripUnavailable(:final cancelled))) => _NoTrip(rideId: rideId, cancelled: cancelled),
        // valueOrNull: `.value` rethrows on an error with no earlier value.
        (AsyncValue(valueOrNull: final r?), AsyncValue(valueOrNull: final l?)) => _OwnerTrip(ride: r, live: l),
        _ => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const InkHeader(title: 'Your trip'),
            Expanded(child: asyncBody(ride.hasError ? ride : live, retry, (_) => const Center(child: CircularProgressIndicator()))),
          ],
        ),
      },
    );
  }
}

/// The trip can't be driven any more: the ride was cancelled or is no longer this owner's.
class _NoTrip extends StatelessWidget {
  const _NoTrip({required this.rideId, required this.cancelled});
  final String rideId;
  final bool cancelled;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const InkHeader(title: 'Your trip'),
      Expanded(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.location_off_outlined, size: 32, color: AppColors.muted),
                const SizedBox(height: 12),
                Text(cancelled ? 'This ride was cancelled.' : "This trip isn't available any more.", textAlign: TextAlign.center),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: () => context.go(Routes.myRide(rideId)), child: const Text('View ride')),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

class _OwnerTrip extends ConsumerStatefulWidget {
  const _OwnerTrip({required this.ride, required this.live});
  final RideSummary ride;
  final LiveSnapshot live;

  @override
  ConsumerState<_OwnerTrip> createState() => _OwnerTripState();
}

class _OwnerTripState extends ConsumerState<_OwnerTrip> {
  bool _busy = false;
  String? _error;

  /// Location permission refused when the tracker tried to start.
  bool _locationOff = false;
  Future<void>? _starting;
  Timer? _opens;
  Timer? _poll;
  StreamSubscription<Object?>? _events;

  /// Read while mounted: heading/end finish their work even if the owner leaves meanwhile.
  late final OwnerTracking _svc;

  /// Before the trip starts, how often the snapshot is reloaded: a booking confirmed meanwhile
  /// sends no /ws event to the owner, and Start trip needs it.
  static const pollEvery = Duration(seconds: 30);

  String get _id => widget.ride.id;
  TripPhase get _phase => widget.live.phase;
  bool get _beforeStart => _phase == TripPhase.notStarted || _phase == TripPhase.heading;
  bool get _tracking => _svc.isTracking(_id);
  DateTime get _headingFrom => widget.live.departAt.subtract(const Duration(minutes: 30));

  @override
  void initState() {
    super.initState();
    _svc = ref.read(ownerTrackingProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
    _armOpensTimer();
    _poll = Timer.periodic(pollEvery, (_) {
      if (mounted && _beforeStart) _reload();
    });
    // A passenger not in the list shares their location: their booking was confirmed after the
    // snapshot was loaded.
    _events = ref.read(chatSocketProvider).events.listen((j) {
      final e = TripEvent.parse(j);
      if (mounted && e is PassengerLocation && e.rideId == _id && !widget.live.passengers.any((p) => p.bookingId == e.bookingId)) {
        _reload();
      }
    });
  }

  @override
  void didUpdateWidget(_OwnerTrip old) {
    super.didUpdateWidget(old);
    if (old.live.phase != _phase) WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
  }

  @override
  void dispose() {
    _opens?.cancel();
    _poll?.cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  /// Fetch the snapshot again now (an invalidate alone waits for a frame an idle screen may not draw).
  void _reload() {
    ref.invalidate(liveTripProvider(_id));
    ref.read(liveTripProvider(_id));
  }

  /// Rebuild when "Heading to pickup" opens (30 min before departure).
  void _armOpensTimer() {
    final wait = _headingFrom.difference(DateTime.now());
    if (_phase == TripPhase.notStarted && wait > Duration.zero && wait < const Duration(hours: 24)) {
      _opens = Timer(wait + const Duration(seconds: 1), () {
        if (mounted) setState(() {});
      });
    }
  }

  /// Tracker runs from heading to end: resume it when the screen opens on a live trip, stop it
  /// once the ride is over (ended here, by the auto-complete job, or cancelled).
  void _followPhase() {
    if (!mounted) return;
    switch (_phase) {
      case TripPhase.heading || TripPhase.inProgress:
        if (!_tracking) _startTracking();
      case TripPhase.completed || TripPhase.cancelled:
        unawaited(_svc.stop(_id)); // also a start still waiting on permission
        ref.invalidate(rideBookingsProvider(_id)); // ratings open
      case TripPhase.notStarted:
        break;
    }
  }

  Future<void> _startTracking() => _starting ??= () async {
    try {
      final ok = await _svc.start(_id);
      if (mounted) setState(() => _locationOff = !ok);
    } finally {
      _starting = null;
    }
  }();

  void _refresh() {
    ref.invalidate(liveTripProvider(_id));
    ref.invalidate(rideProvider(_id));
    ref.invalidate(myRidesProvider);
  }

  Future<void> _act(Future<void> Function() call, {Future<void> Function()? after, bool ending = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await call();
      await after?.call();
      if (mounted) _refresh();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = tripErrorText(e, departAt: widget.live.departAt, ending: ending));
      if (e is ApiError && e.status == 409) _refresh(); // the phase may have moved on elsewhere
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _heading() => _act(() => ref.read(tripRepoProvider).heading(_id), after: _startTracking);

  Future<void> _start() async {
    final ok = await confirm(
      context,
      title: 'Start the trip?',
      body: 'Requests still waiting on this ride close, and passengers stop sharing their location.',
      action: 'Start trip',
      cancel: 'Not yet',
    );
    if (ok && mounted) await _act(() => ref.read(tripRepoProvider).start(_id));
  }

  Future<void> _end() async {
    final ok = await confirm(
      context,
      title: 'End the trip?',
      body: 'Your ride and its bookings are marked completed, ratings open and location sharing stops.',
      action: 'End trip',
      cancel: 'Keep driving',
    );
    if (!ok || !mounted) return;
    await _act(
      () => ref.read(tripRepoProvider).end(_id),
      ending: true,
      after: () async {
        final stopping = _svc.stop(_id);
        if (mounted) ref.invalidate(rideBookingsProvider(_id));
        await stopping;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final ride = widget.ride;
    final live = widget.live;
    final beforeStart = _beforeStart;
    final car = live.latestPoint?.geo;
    final subtitle = switch (_phase) {
      TripPhase.notStarted => 'Departs ${rideDateTime(live.departAt)}',
      TripPhase.heading => 'On the way to pickup',
      TripPhase.inProgress => 'Trip in progress',
      TripPhase.completed => 'Trip ended',
      TripPhase.cancelled => 'Ride cancelled',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(title: '${live.originName} → ${live.destinationName}', subtitle: subtitle),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                TripMap(
                  polyline: live.polyline,
                  origin: live.origin.geo,
                  destination: live.destination.geo,
                  pickup: live.pickup,
                  drop: live.drop,
                  car: car,
                  passengers: beforeStart ? live.passengers : const [],
                  height: 300,
                  follow: car,
                ),
                const SizedBox(height: 12),
                if (live.pickup != null) _PickupCard(pickup: live.pickup!, departAt: live.departAt),
                if (_locationOff && (_phase == TripPhase.heading || _phase == TripPhase.inProgress)) ...[
                  const SizedBox(height: 12),
                  _LocationOffCard(onRetry: _startTracking),
                ],
                const SizedBox(height: 16),
                ..._actions(t),
                const SizedBox(height: 20),
                SectionLabel('CONFIRMED PASSENGERS · ${live.passengers.length}'),
                const SizedBox(height: 8),
                if (live.passengers.isEmpty)
                  Text('No confirmed passengers yet.', style: t.bodyMedium?.copyWith(color: AppColors.muted)),
                for (final p in live.passengers) _PassengerCard(passenger: p, pickup: live.pickup?.point, showPoint: beforeStart),
                if (ride.vehicle.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(ride.vehicle, style: t.bodySmall?.copyWith(color: AppColors.muted)),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _actions(TextTheme t) {
    Widget note(String s) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(s, style: t.bodySmall?.copyWith(color: AppColors.muted)),
    );
    Widget primary(String label, IconData icon, VoidCallback? onPressed) => FilledButton.icon(
      onPressed: _busy ? null : onPressed,
      icon: Icon(icon),
      label: Text(label),
    );
    final error = _error == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: t.bodyMedium?.copyWith(color: AppColors.danger)),
          );
    final sharing = _tracking ? note('Sharing your location with confirmed passengers until you end the trip.') : null;
    switch (_phase) {
      case TripPhase.notStarted:
        final open = !DateTime.now().isBefore(_headingFrom);
        return [
          primary('Heading to pickup', Icons.near_me_outlined, open ? _heading : null),
          note(
            open
                ? 'Tells your passengers you are on the way and shares your location until you end the trip.'
                : 'Available from ${rideTime(_headingFrom)}, 30 minutes before departure.',
          ),
          ?error,
        ];
      case TripPhase.heading:
        final none = widget.live.passengers.isEmpty;
        return [
          primary('Start trip', Icons.play_arrow_rounded, none ? null : _start),
          if (none) note('You need at least one confirmed passenger to start the trip.'),
          ?sharing,
          ?error,
        ];
      case TripPhase.inProgress:
        return [primary('End trip', Icons.flag_outlined, _end), ?sharing, ?error];
      case TripPhase.completed:
        return [
          Text('Trip ended. Thanks for driving.', style: t.titleMedium),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => context.go(Routes.myRide(_id)),
            child: const Text('Rate your passengers'),
          ),
        ];
      case TripPhase.cancelled:
        return [Text('This ride was cancelled.', style: t.titleMedium)];
    }
  }
}

class _PickupCard extends StatelessWidget {
  const _PickupCard({required this.pickup, required this.departAt});
  final MeetPoint pickup;
  final DateTime departAt;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('PICKUP · ${rideTime(departAt)}', style: t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted)),
            const SizedBox(height: 2),
            Text(pickup.name, style: t.titleMedium),
            if (pickup.address.isNotEmpty) Text(pickup.address, style: t.bodySmall),
            if (pickup.note != null && pickup.note!.isNotEmpty) Text(pickup.note!, style: t.bodySmall),
            OpenInMapsButton(point: pickup),
          ],
        ),
      ),
    );
  }
}

class _LocationOffCard extends StatelessWidget {
  const _LocationOffCard({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      color: AppColors.accentSoft.withValues(alpha: 0.18),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Location is off', style: t.titleMedium),
            const SizedBox(height: 4),
            Text(
              defaultTargetPlatform == TargetPlatform.iOS
                  ? "Your passengers can't see where you are. Allow location for Sahyatri (\"Always\" keeps it "
                        'working with the screen off), then try again.'
                  : "Your passengers can't see where you are. Allow location for Sahyatri, then try again.",
              style: t.bodyMedium,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(onPressed: () => unawaited(Geolocator.openAppSettings()), child: const Text('Open settings')),
                const SizedBox(width: 8),
                TextButton(onPressed: onRetry, child: const Text('Try again')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PassengerCard extends StatelessWidget {
  const _PassengerCard({required this.passenger, required this.pickup, required this.showPoint});
  final LivePassenger passenger;
  final GeoPoint? pickup;
  final bool showPoint;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = passenger;
    final where = !showPoint
        ? null
        : p.point == null
        ? 'Not sharing location'
        : pickup == null
        ? 'Sharing location'
        : '${distanceText(distanceMeters(p.point!.geo, pickup!))} from pickup';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: AppColors.lineSoft,
            foregroundColor: AppColors.ink,
            child: Text(initials(p.name)),
          ),
          title: Text(p.name, style: t.titleSmall),
          subtitle: Text(['${p.seats} seat${p.seats == 1 ? '' : 's'}', ?where].join(' · ')),
        ),
      ),
    );
  }
}
