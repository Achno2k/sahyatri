import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/location/location_service.dart';
import '../../../core/map/geo.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../rides/data/rides_repo.dart';
import '../data/trip_repo.dart';
import 'passenger_trip.dart';
import 'trip_map.dart';
import 'widgets.dart';

/// Shortest gap between two own-position posts (server allows 12 a minute).
const shareEvery = Duration(seconds: 10);

/// Routes.pickup(bookingId): owner's car on the way to the pickup, own position, distance and ETA,
/// "I'm here" / "Running late", chat. Shares own location only while this screen is open and in front.
class PickupScreen extends StatelessWidget {
  const PickupScreen({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context) => PassengerTripLoader(
    bookingId: bookingId,
    title: 'Pickup',
    builder: (_, b, live) => _Pickup(booking: b, live: live),
  );
}

class _Pickup extends ConsumerStatefulWidget {
  const _Pickup({required this.booking, required this.live});
  final Booking booking;
  final LiveSnapshot live;

  @override
  ConsumerState<_Pickup> createState() => _PickupState();
}

class _PickupState extends ConsumerState<_Pickup> {
  StreamSubscription<GeoFix>? _sub;
  late final AppLifecycleListener _lifecycle;
  GeoPoint? _me;
  DateTime? _lastSent;
  bool _sharing = true; // false once the server says tracking is off
  LocPermission? _permission;
  TripSignal? _sending;
  bool _left = false;
  bool _requesting = false;
  bool _asked = false; // the permission prompt shows at most once a visit; after a denial only the button asks

  /// App in front (resumed).
  bool _foreground = switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => true,
    _ => false,
  };

  /// This route is the top of its navigator and its tab is the selected one.
  bool _visible = false;

  /// Own location may be read and posted right now.
  bool get _canShare => mounted && !_left && _sharing && _foreground && _visible;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (s) {
        _foreground = s == AppLifecycleState.resumed;
        _syncSharing();
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // An inactive tab of the indexed-stack shell has tickers off; a route pushed on top makes this
    // one not current. Both rebuild dependents when they change.
    final visible = TickerMode.valuesOf(context).enabled && (ModalRoute.of(context)?.isCurrent ?? true);
    if (visible == _visible) return;
    _visible = visible;
    _syncSharing();
  }

  @override
  void didUpdateWidget(_Pickup old) {
    super.didUpdateWidget(old);
    if (old.live.phase != widget.live.phase) WidgetsBinding.instance.addPostFrameCallback((_) => _followPhase());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _stopSharing();
    super.dispose();
  }

  /// Trip started → live trip; ended → arrived. Sharing stops with this screen.
  void _followPhase() {
    if (!mounted || _left) return;
    final to = switch (widget.live.phase) {
      TripPhase.inProgress => Routes.liveTrip(widget.booking.id),
      TripPhase.completed => Routes.arrived(widget.booking.id),
      _ => null,
    };
    if (to == null) return;
    _left = true;
    _stopSharing();
    ref.invalidate(bookingProvider(widget.booking.id));
    ref.invalidate(myBookingsProvider);
    context.pushReplacement(to);
  }

  void _syncSharing() => _canShare ? unawaited(_startSharing()) : _stopSharing();

  bool get _granted => _permission == LocPermission.whileInUse || _permission == LocPermission.always;

  /// [ask]: the passenger tapped "Share my location" (may prompt again after a denial).
  Future<void> _startSharing({bool ask = false}) async {
    if (_sub != null || _requesting || !_canShare) return;
    // A denial closes the OS dialog with a resume: never re-prompt on our own.
    if (_asked && !_granted && !ask && _permission != LocPermission.deniedForever) return;
    _asked = true;
    final loc = ref.read(locationServiceProvider);
    _requesting = true;
    final p = await loc.request(always: false).catchError((_) => LocPermission.denied);
    _requesting = false;
    if (!mounted) return;
    setState(() => _permission = p);
    // Things may have changed while the permission prompt was up: check again.
    if (p != LocPermission.whileInUse && p != LocPermission.always) return;
    if (_sub != null || !_canShare) return;
    _sub = loc.watch().listen(_onFix, onError: (_) {});
  }

  void _stopSharing() {
    _sub?.cancel();
    _sub = null;
  }

  void _onFix(GeoFix fix) {
    if (!_canShare) return _stopSharing();
    setState(() => _me = fix.point);
    final now = DateTime.now();
    if (widget.live.phase != TripPhase.heading) return;
    if (_lastSent != null && now.difference(_lastSent!) < shareEvery) return;
    _lastSent = now;
    unawaited(
      ref.read(tripRepoProvider).shareLocation(widget.booking.id, fix).catchError((Object e) {
        if (e is ApiError && e.code == 'tracking_off') {
          _sharing = false;
          _stopSharing();
        }
      }),
    );
  }

  Future<void> _signal(TripSignal kind) async {
    setState(() => _sending = kind);
    final owner = widget.booking.ride.driverName;
    String text;
    try {
      await ref.read(tripRepoProvider).signal(widget.booking.id, kind, clientMsgId: const Uuid().v4());
      text = 'Sent “${kind.label}” to $owner.';
    } on ApiException catch (e) {
      text = e.message;
    }
    if (!mounted) return;
    setState(() => _sending = null);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = widget.booking;
    final live = widget.live;
    final owner = b.ride.driverName;
    final car = live.latestPoint?.geo;
    final pickup = live.pickup ?? b.pickup;
    final target = _me ?? pickup?.point;
    final eta = live.etaTo == 'pickup' ? live.etaS : null;
    final label = t.labelSmall?.copyWith(letterSpacing: 1.4, color: AppColors.muted);
    final headline = switch ((car, eta)) {
      (null, _) => '$owner is getting ready',
      (_, final s?) when s < 60 => '$owner is almost there',
      _ => '$owner is on the way',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkHeader(title: headline, subtitle: pickup == null ? null : 'Pickup · ${pickup.name}'),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              TripMap(polyline: null, pickup: pickup, car: car, me: _me, height: 260, follow: car),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('$owner · ${b.ride.vehicle}', style: t.titleSmall),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _Stat(
                              label: _me != null ? 'FROM YOU' : 'FROM PICKUP',
                              value: car == null || target == null ? '—' : distanceText(distanceMeters(car, target)),
                            ),
                          ),
                          Expanded(
                            child: _Stat(label: 'ARRIVES IN', value: eta == null ? '—' : etaText(eta)),
                          ),
                        ],
                      ),
                      if (pickup != null) ...[
                        const Divider(height: 24),
                        Text(pickup.name, style: t.titleSmall),
                        if (pickup.address.isNotEmpty) Text(pickup.address, style: t.bodySmall),
                        OpenInMapsButton(point: pickup),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('TELL $owner'.toUpperCase(), style: label),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final (i, kind) in TripSignal.values.indexed) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: kind == TripSignal.here
                          ? FilledButton(onPressed: _sending == null ? () => _signal(kind) : null, child: Text(kind.label))
                          : OutlinedButton(onPressed: _sending == null ? () => _signal(kind) : null, child: Text(kind.label)),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => context.push(Routes.chatForRide(b.ride.id)),
                icon: const Icon(Icons.chat_bubble_outline),
                label: Text('Chat with $owner'),
              ),
              const SizedBox(height: 16),
              Text(
                _locationNote(owner),
                style: t.bodySmall?.copyWith(color: AppColors.muted),
                textAlign: TextAlign.center,
              ),
              if (_permission != null && !_granted && _sharing)
                TextButton(
                  onPressed: _permission == LocPermission.deniedForever
                      ? () => unawaited(openLocationSettings())
                      : () => _startSharing(ask: true),
                  child: Text(_permission == LocPermission.deniedForever ? 'Open settings to share location' : 'Share my location'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  String _locationNote(String owner) => switch (_permission) {
    LocPermission.deniedForever => 'Location is blocked for Sahyatri. Allow it in settings so $owner can see where you are.',
    LocPermission.denied => 'Location is off for Sahyatri, so $owner can\'t see where you are.',
    LocPermission.serviceOff => 'Turn on location so $owner can see where you are.',
    _ => 'Your location is shared with $owner only while this screen is open.',
  };
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: t.labelSmall?.copyWith(letterSpacing: 1.2, color: AppColors.muted)),
        const SizedBox(height: 2),
        Text(value, style: t.headlineSmall),
      ],
    );
  }
}
