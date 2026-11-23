import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/map/geo.dart';
import 'package:sahyatri/features/trip/data/trip_repo.dart';

import '../../support/fake_api.dart';
import 'trip_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized(); // the fee switch listens to app lifecycle
  test('snapshot parses the contract shape', () {
    final s = LiveSnapshot.fromJson(liveJson(phase: 'heading', point: true, passengers: true));
    expect(s.phase, TripPhase.heading);
    expect(s.latestPoint!.lat, 18.55);
    expect(s.etaS, 420);
    expect(s.etaTo, 'pickup');
    expect(s.pickup!.name, 'HP Petrol Pump, Baner');
    expect(s.pickup!.mapsUrl.toString(), 'https://www.google.com/maps/search/?api=1&query=18.56,73.79');
    expect(s.passengers.single.name, 'Aditya Patel');
    expect(s.passengers.single.point, isNull);
    expect(LiveSnapshot.fromJson(liveJson()).latestPoint, isNull);
  });

  test('events apply to their ride only', () {
    var s = LiveSnapshot.fromJson(liveJson(phase: 'heading', passengers: true));
    s = s.apply(TripEvent.parse(rideLocation(18.6, 73.8, eta: 60))!);
    expect((s.latestPoint!.lat, s.etaS), (18.6, 60));
    s = s.apply(TripEvent.parse({...rideLocation(1, 1), 'ride_id': 'other'})!);
    expect(s.latestPoint!.lat, 18.6);
    s = s.apply(
      TripEvent.parse({
        'type': 'passenger_location',
        'ride_id': 'r1',
        'booking_id': 'b1',
        'passenger_id': 'u1',
        'point': livePoint(18.57, 73.79),
      })!,
    );
    expect(s.passengers.single.point!.lat, 18.57);
    s = s.apply(TripEvent.parse(rideTrip('in_progress'))!);
    expect((s.phase, s.status), (TripPhase.inProgress, 'in_progress'));
    expect(TripEvent.parse({'type': 'message', 'message': {}}), isNull);
    expect(TripEvent.parse({'type': 'ride_location', 'ride_id': 'r1'}), isNull); // malformed
  });

  test('repo sends the contract bodies', () async {
    final api = FakeApi({
      'POST /bookings/b1/signal': (_) => (201, {}),
      'POST /bookings/b1/location': (_) => (204, null),
      'POST /rides/r1/heading': (_) => (200, {}),
      'POST /rides/r1/start': (_) => (200, {}),
      'POST /rides/r1/end': (_) => (200, {}),
      'POST /rides/r1/location': (_) => (200, {'accepted': 1}),
    });
    FlutterSecureStorage.setMockInitialValues({});
    final repo = TripRepo(ApiClient(baseUrl: 'http://test/v1', tokens: TokenStore(), adapter: api));
    final at = DateTime.utc(2026, 12, 1, 0, 40);
    final p = GeoFix(point: const GeoPoint(18.5, 73.8), accuracy: 5, recordedAt: at);

    await repo.signal('b1', TripSignal.here, clientMsgId: 'c1');
    await repo.shareLocation('b1', p);
    await repo.heading('r1');
    await repo.start('r1');
    await repo.end('r1');
    await repo.uploadFixes('r1', [p]);

    Object? body(String key) => api.calls.lastWhere((r) => '${r.method} ${r.path}' == key).data;
    expect(body('POST /bookings/b1/signal'), {'kind': 'here', 'client_msg_id': 'c1'});
    expect(body('POST /bookings/b1/location'), {
      'lat': 18.5,
      'lng': 73.8,
      'accuracy_m': 5.0,
      'speed_mps': null,
      'heading_deg': null,
      'recorded_at': '2026-12-01T00:40:00.000Z',
    });
    expect((body('POST /rides/r1/location') as Map)['points'], [fixToPoint(p)]);
    expect(
      [
        for (final k in ['heading', 'start', 'end']) api.count('POST /rides/r1/$k'),
      ],
      [1, 1, 1],
    );
  });

  test('fee switch reads GET /config and is off when missing', () async {
    for (final (handler, want) in [
      ((_) => (200, {'booking_fee_enabled': true}), true),
      ((_) => (200, {'booking_fee_enabled': false}), false),
      (null, false), // 404
    ]) {
      final api = FakeApi({'GET /config': ?handler});
      final c = tripContainer(api, []);
      expect(await c.read(feeEnabledProvider.future), want);
      c.dispose();
    }
  });

  test('live trip: snapshot, then socket events, reload on phase change and reconnect', () async {
    var phase = 'heading';
    final api = FakeApi({'GET /rides/r1/live': (_) => (200, liveJson(phase: phase, point: true))});
    final sockets = <FakeSocket>[];
    final c = tripContainer(api, sockets);
    addTearDown(c.dispose);
    final seen = <LiveSnapshot>[];
    c.listen(liveTripProvider('r1'), (_, v) {
      if (v.valueOrNull case final s?) seen.add(s);
    }, fireImmediately: true);
    await pumpEventQueue();
    expect(seen.last.latestPoint!.lat, 18.55);

    sockets.last.push(rideLocation(18.7, 73.7, eta: 30));
    await pumpEventQueue();
    expect((seen.last.latestPoint!.lat, seen.last.etaS), (18.7, 30));

    final loads = api.count('GET /rides/r1/live'); // first load + one on connect
    phase = 'in_progress';
    sockets.last.push(rideTrip('in_progress'));
    await pumpEventQueue();
    expect(seen.last.phase, TripPhase.inProgress);
    expect(api.count('GET /rides/r1/live'), loads + 1);
  });
}
