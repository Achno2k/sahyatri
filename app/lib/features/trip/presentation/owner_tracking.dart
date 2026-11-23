import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';
import '../../../core/format.dart';
import '../../../core/location/owner_tracker.dart';
import '../../inbox/data/chat_socket.dart';
import '../data/trip_repo.dart';

/// Starts and stops the owner tracker for a ride, and keeps it tied to that ride wherever the
/// owner is in the app: a start (even one still waiting on the permission dialog) is stopped
/// when /ws says the ride completed or was cancelled, with no trip screen open. After a /ws
/// reconnect it rechecks GET /rides/{id}/live, since missed events are not replayed.
final ownerTrackingProvider = Provider<OwnerTracking>((ref) {
  final t = OwnerTracking(ref);
  ref.listen<AuthStatus>(sessionProvider, (_, next) {
    if (next == AuthStatus.signedOut) t._unwatch();
  });
  ref.onDispose(t._unwatch);
  return t;
});

class OwnerTracking {
  OwnerTracking(this._ref);
  final Ref _ref;

  /// The ride the latest start was asked for (active or pending); null once stopped.
  String? _ride;
  int _starts = 0;
  ProviderSubscription<ChatSocket>? _socket;
  final _subs = <StreamSubscription<Object?>>[];

  OwnerTracker get _tracker => _ref.read(ownerTrackerProvider);

  bool isTracking(String rideId) => _tracker.activeRideId == rideId;

  /// Same contract as [OwnerTracker.start].
  Future<bool> start(String rideId) async {
    final mine = ++_starts;
    _ride = rideId;
    _watch();
    final ok = await _tracker.start(rideId, ownerFixUploader(_ref.read(tripRepoProvider)));
    // Refused (permission, location off): nothing to follow any more.
    if (!ok && mine == _starts && _ride == rideId && _tracker.activeRideId != rideId) _unwatch();
    return ok;
  }

  /// Stops tracking [rideId], or a start for it still waiting on permission (the tracker's stop
  /// generation makes that start give up). Another ride's tracking is left alone.
  Future<void> stop(String rideId) {
    if (_ride != rideId && _tracker.activeRideId != rideId) return Future.value();
    _unwatch();
    return _tracker.stop();
  }

  void _watch() {
    _socket ??= _ref.listen<ChatSocket>(chatSocketProvider, (_, s) => _listen(s), fireImmediately: true);
  }

  void _listen(ChatSocket socket) {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs
      ..clear()
      ..add(socket.events.listen((j) {
        final e = TripEvent.parse(j);
        final ride = _ride;
        if (e is RideTripChanged && e.rideId == ride && (e.phase == TripPhase.completed || e.phase == TripPhase.cancelled)) {
          unawaited(stop(ride!));
        }
      }))
      ..add(socket.connected.listen((_) => unawaited(_recheck())));
  }

  Future<void> _recheck() async {
    final ride = _ride;
    if (ride == null) return;
    try {
      final s = await _ref.read(tripRepoProvider).live(ride);
      if (s.phase == TripPhase.completed || s.phase == TripPhase.cancelled) await stop(ride);
    } on ApiError catch (e) {
      if (e.status == 403 || e.status == 404) await stop(ride);
    } catch (_) {
      // Offline: the next reconnect checks again; tracking_off stops the uploads meanwhile.
    }
  }

  void _unwatch() {
    _ride = null;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _socket?.close();
    _socket = null;
  }
}

/// The owner tracker's uploader: POST /rides/{id}/location. A 409 `tracking_off` (ride ended,
/// cancelled or not ours) becomes [TrackingEnded], which stops the tracker. Other errors are
/// rethrown so the tracker keeps the fixes for its next flush.
FixUploader ownerFixUploader(TripRepo repo) => (rideId, batch) async {
  try {
    await repo.uploadFixes(rideId, batch);
  } on ApiError catch (e) {
    if (e.status == 409 && e.code == 'tracking_off') throw TrackingEnded();
    rethrow;
  }
};

/// Clear copy for the trip write refusals (openapi Conflict codes).
/// [ending]: the refused call was End trip.
String tripErrorText(ApiException e, {DateTime? departAt, bool ending = false}) {
  if (e is ApiError) {
    switch (e.code) {
      case 'too_early':
        final from = departAt == null ? '30 minutes before departure' : '${rideTime(departAt.subtract(const Duration(minutes: 30)))}, 30 minutes before departure';
        return 'Too early. You can head out from $from.';
      case 'no_confirmed_bookings':
        return 'You need at least one confirmed passenger to start the trip.';
      case 'invalid_state':
        return ending
            ? 'The trip has to be started before it can be ended.'
            : "This ride can't do that any more. Pull down to refresh.";
    }
  }
  return e.message;
}
