import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/location/location_service.dart';
import '../../inbox/data/chat_socket.dart';
import 'trip_models.dart';

export 'trip_models.dart';

/// GET /config `booking_fee_enabled`, read at start and again on every app resume.
/// False when missing or unreachable (launch setting); a failed read is retried by the next
/// screen that asks, a good one is kept until the next resume.
final feeEnabledProvider = FutureProvider.autoDispose<bool>((ref) async {
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  try {
    final j = await ref.watch(apiClientProvider).get('/config');
    ref.keepAlive();
    return (j as Map?)?['booking_fee_enabled'] == true;
  } catch (_) {
    return false;
  }
});

final tripRepoProvider = Provider((ref) => TripRepo(ref.watch(apiClientProvider)));

/// The caller may no longer see this ride's trip: the ride or booking was cancelled, or
/// GET /rides/{id}/live was refused (403/404). Its exact points are dropped, not kept.
class TripUnavailable implements Exception {
  const TripUnavailable({this.cancelled = false});
  final bool cancelled;
}

/// GET /rides/{id}/live, then kept current by /ws trip events. Reloads after every (re)connect
/// (the server does not replay) and on each trip phase change. Errors with [TripUnavailable]
/// on cancel or refused access; keeps the last good snapshot on other (transient) failures.
final liveTripProvider = StreamProvider.autoDispose.family<LiveSnapshot, String>((ref, rideId) {
  final repo = ref.watch(tripRepoProvider);
  final socket = ref.watch(chatSocketProvider);
  final out = StreamController<LiveSnapshot>();
  LiveSnapshot? snap;
  var gen = 0;

  void lost({bool cancelled = false}) {
    gen++; // drop loads in flight
    snap = null;
    if (!out.isClosed) out.addError(TripUnavailable(cancelled: cancelled));
  }

  Future<void> load() async {
    final mine = ++gen;
    try {
      final s = await repo.live(rideId);
      if (mine != gen || out.isClosed) return;
      if (s.phase == TripPhase.cancelled) {
        lost(cancelled: true);
      } else {
        out.add(snap = s);
      }
    } on ApiError catch (e, st) {
      if (mine != gen || out.isClosed) return;
      if (e.status == 403 || e.status == 404) {
        lost();
      } else if (snap == null) {
        out.addError(e, st);
      }
    } catch (e, st) {
      if (mine == gen && snap == null && !out.isClosed) out.addError(e, st); // keep showing the last good one otherwise
    }
  }

  final subs = [
    socket.events.listen((j) {
      final e = TripEvent.parse(j);
      if (e == null || e.rideId != rideId || out.isClosed) return;
      if (snap == null) {
        // First load (or a reload after access was lost) in flight: its answer may predate this
        // phase change, so load again (the bumped gen drops the older answer).
        if (e is RideTripChanged) unawaited(load());
        return;
      }
      if (e is RideTripChanged && e.phase == TripPhase.cancelled) {
        lost(cancelled: true);
        return;
      }
      out.add(snap = snap!.apply(e));
      if (e is RideTripChanged) unawaited(load());
    }),
    socket.connected.listen((_) => unawaited(load())),
  ];
  ref.onDispose(() {
    for (final s in subs) {
      s.cancel();
    }
    out.close();
  });
  unawaited(load());
  return out.stream;
});

/// Counts this ride's trip phase changes on /ws, plus every (re)connect (the server does not
/// replay, so a listener should refetch on each tick). Keeps the shared socket open while watched.
final tripChangesProvider = StreamProvider.autoDispose.family<int, String>((ref, rideId) {
  final socket = ref.watch(chatSocketProvider);
  final out = StreamController<int>();
  var n = 0;
  void tick() {
    if (!out.isClosed) out.add(++n);
  }
  final subs = [
    socket.events.listen((j) {
      final e = TripEvent.parse(j);
      if (e is RideTripChanged && e.rideId == rideId) tick();
    }),
    socket.connected.listen((_) => tick()),
  ];
  ref.onDispose(() {
    for (final s in subs) {
      s.cancel();
    }
    out.close();
  });
  return out.stream;
});

/// Trip endpoints. Each throws [ApiException].
class TripRepo {
  TripRepo(this._api);
  final ApiClient _api;

  Future<LiveSnapshot> live(String rideId) async => LiveSnapshot.fromJson((await _api.get('/rides/$rideId/live')) as Json);

  // Passenger.

  /// "I'm here" / "Running late": the server posts it as a chat message to the driver plus a push.
  /// Reuse [clientMsgId] when retrying the same tap.
  Future<void> signal(String bookingId, TripSignal kind, {String? clientMsgId}) =>
      _api.post('/bookings/$bookingId/signal', data: {'kind': kind.wire, 'client_msg_id': clientMsgId ?? const Uuid().v4()});

  /// Own position while the pickup screen is open. Server takes it only while the ride is heading
  /// (409 tracking_off otherwise).
  Future<void> shareLocation(String bookingId, GeoFix fix) => _api.post('/bookings/$bookingId/location', data: fixToPoint(fix));

  // Owner.

  Future<void> heading(String rideId) => _api.post('/rides/$rideId/heading');
  Future<void> start(String rideId) => _api.post('/rides/$rideId/start');
  Future<void> end(String rideId) => _api.post('/rides/$rideId/end');

  /// Up to 20 background fixes. 409 `tracking_off` means stop tracking. Usable as the tracker's FixUploader.
  Future<void> uploadFixes(String rideId, List<GeoFix> fixes) => _api.post(
    '/rides/$rideId/location',
    data: {
      'points': [for (final f in fixes) fixToPoint(f)],
    },
  );
}

/// openapi `LocationPoint` body for one fix.
Map<String, Object?> fixToPoint(GeoFix f) => {
  'lat': f.point.lat,
  'lng': f.point.lng,
  'accuracy_m': f.accuracy,
  'speed_mps': f.speed,
  'heading_deg': f.heading,
  'recorded_at': f.recordedAt.toUtc().toIso8601String(),
};
