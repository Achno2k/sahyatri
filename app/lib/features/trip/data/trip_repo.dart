import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_client.dart';
import '../../inbox/data/chat_socket.dart';
import 'trip_models.dart';

export 'trip_models.dart';

/// GET /config `booking_fee_enabled`. False when missing or unreachable (launch setting);
/// a failed read is retried by the next screen that asks, a good one is kept.
final feeEnabledProvider = FutureProvider.autoDispose<bool>((ref) async {
  try {
    final j = await ref.watch(apiClientProvider).get('/config');
    ref.keepAlive();
    return (j as Map?)?['booking_fee_enabled'] == true;
  } catch (_) {
    return false;
  }
});

final tripRepoProvider = Provider((ref) => TripRepo(ref.watch(apiClientProvider)));

/// GET /rides/{id}/live, then kept current by /ws trip events. Reloads after every (re)connect
/// (the server does not replay) and on each trip phase change.
final liveTripProvider = StreamProvider.autoDispose.family<LiveSnapshot, String>((ref, rideId) {
  final repo = ref.watch(tripRepoProvider);
  final socket = ref.watch(chatSocketProvider);
  final out = StreamController<LiveSnapshot>();
  LiveSnapshot? snap;
  var gen = 0;

  Future<void> load() async {
    final mine = ++gen;
    try {
      final s = await repo.live(rideId);
      if (mine != gen || out.isClosed) return;
      out.add(snap = s);
    } catch (e, st) {
      if (snap == null && !out.isClosed) out.addError(e, st); // keep showing the last good one otherwise
    }
  }

  final subs = [
    socket.events.listen((j) {
      final e = TripEvent.parse(j);
      if (e == null || e.rideId != rideId || snap == null || out.isClosed) return;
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

  /// Own position while the pickup screen is open (openapi `LocationPoint`).
  /// Server takes it only while the ride is heading (409 tracking_off otherwise).
  Future<void> shareLocation(String bookingId, Map<String, Object?> point) => _api.post('/bookings/$bookingId/location', data: point);

  // Owner.

  Future<void> heading(String rideId) => _api.post('/rides/$rideId/heading');
  Future<void> start(String rideId) => _api.post('/rides/$rideId/start');
  Future<void> end(String rideId) => _api.post('/rides/$rideId/end');

  /// Up to 20 background fixes (openapi `LocationPoint` each). 409 `tracking_off` means stop tracking.
  Future<void> uploadFixes(String rideId, List<Map<String, Object?>> points) =>
      _api.post('/rides/$rideId/location', data: {'points': points});
}

/// openapi `LocationPoint` body from raw values.
Map<String, Object?> locationPoint({
  required double lat,
  required double lng,
  double? accuracyM,
  double? speedMps,
  double? headingDeg,
  required DateTime recordedAt,
}) => {
  'lat': lat,
  'lng': lng,
  'accuracy_m': accuracyM,
  'speed_mps': speedMps,
  'heading_deg': headingDeg,
  'recorded_at': recordedAt.toUtc().toIso8601String(),
};
