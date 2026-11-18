import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/map/geo.dart';
import 'package:sahyatri/core/router.dart';
import 'package:sahyatri/features/inbox/data/chat_socket.dart';
import 'package:sahyatri/main.dart';

import '../../support/fake_api.dart';

const pickupJson = {
  'name': 'HP Petrol Pump, Baner',
  'address': 'Baner Road, Pune',
  'lat': 18.56,
  'lng': 73.79,
  'note': 'Near the air pump',
};
const dropJson = {'name': 'Dadar Railway Station', 'address': 'Dadar West, Mumbai', 'lat': 19.02, 'lng': 72.84, 'note': null};
const routeLine = '_p~iF~ps|U_ulLnnqC_mqNvxq`@';

Map<String, Object?> livePoint(double lat, double lng) => {
  'lat': lat,
  'lng': lng,
  'accuracy_m': 8,
  'speed_mps': 10,
  'heading_deg': 90,
  'recorded_at': '2026-12-01T00:40:00Z',
};

/// openapi `LiveSnapshot`.
Map<String, Object?> liveJson({String phase = 'not_started', bool point = false, bool passengers = false, String status = 'scheduled'}) => {
  'ride_id': 'r1',
  'status': status,
  'trip_phase': phase,
  'depart_at': '2026-12-01T01:00:00Z',
  'heading_at': phase == 'not_started' ? null : '2026-12-01T00:35:00Z',
  'started_at': null,
  'completed_at': null,
  'latest_point': point ? livePoint(18.55, 73.83) : null,
  'eta_s': point ? 420 : null,
  'eta_to': point ? (phase == 'in_progress' ? 'drop' : 'pickup') : null,
  'route_polyline': routeLine,
  'origin': {'name': 'Pune', 'lat': 18.52, 'lng': 73.85},
  'destination': {'name': 'Mumbai', 'lat': 19.07, 'lng': 72.87},
  'pickup': pickupJson,
  'drop': dropJson,
  'passengers': [
    if (passengers)
      {
        'booking_id': 'b1',
        'passenger': {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null},
        'seats': 1,
        'point': null,
      },
  ],
};

Map<String, Object?> rideLocation(double lat, double lng, {int? eta}) => {
  'type': 'ride_location',
  'ride_id': 'r1',
  'point': livePoint(lat, lng),
  'eta_s': eta,
  'eta_to': 'pickup',
};

Map<String, Object?> rideTrip(String phase) => {'type': 'ride_trip', 'ride_id': 'r1', 'trip_phase': phase, 'at': '2026-12-01T00:40:00Z'};

/// Fake /ws: frames pushed by the test.
class FakeSocket implements LiveSocket {
  final _ctl = StreamController<dynamic>();
  @override
  Future<void> get ready async {}
  @override
  Stream<dynamic> get stream => _ctl.stream;
  @override
  Future<void> close() async => _ctl.close();
  void push(Map<String, Object?> frame) => _ctl.add(jsonEncode(frame));
  bool get closed => _ctl.isClosed;
}

/// Overrides that make every /ws connection a [FakeSocket] collected in [sockets].
List<Override> socketOverride(List<FakeSocket> sockets) => [
  socketConnectorProvider.overrideWithValue((_) {
    final s = FakeSocket();
    sockets.add(s);
    return s;
  }),
];

ProviderContainer tripContainer(FakeApi api, List<FakeSocket> sockets, {FakeLocation? location}) {
  FlutterSecureStorage.setMockInitialValues({'access_token': 'a1', 'refresh_token': 'r1'});
  return ProviderContainer(
    overrides: [
      apiClientProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api)),
      ...socketOverride(sockets),
      if (location != null) locationServiceProvider.overrideWithValue(location),
    ],
  );
}

const arjun = {'id': 'd1', 'name': 'Arjun Mehta', 'photo_url': null, 'rating_avg': 4.8, 'rating_count': 12};

/// openapi `RideSummary`.
Map<String, Object?> rideSummary({String phase = 'not_started', String status = 'scheduled', bool fee = false}) => {
  'id': 'r1',
  'driver': arjun,
  'vehicle': {'make': 'Maruti', 'model': 'Ciaz', 'color': 'White', 'plate': 'MH12AB4242'},
  'origin': {'name': 'Pune', 'lat': 18.52, 'lng': 73.85},
  'destination': {'name': 'Mumbai', 'lat': 19.07, 'lng': 72.87},
  'depart_at': '2026-12-01T01:00:00Z',
  'arrive_at': '2026-12-01T04:10:00Z',
  'seats_total': 3,
  'seats_left': 2,
  'price_paise': 45000,
  'fee_paise': fee ? 1900 : 0,
  'currency': 'INR',
  'booking_mode': 'instant',
  'status': status,
  'trip_phase': phase,
  'bookable_until': '2026-12-01T01:00:00Z',
  'booking_open': status == 'scheduled',
  'pending_requests': null,
  'confirmed_seats': null,
};

/// openapi `Booking` as its passenger (u1) sees it.
Map<String, Object?> bookingJson({
  String status = 'confirmed',
  String phase = 'not_started',
  bool fee = false,
  bool canRate = false,
  Map<String, Object?>? myRating,
}) {
  final exact = status == 'confirmed' || status == 'completed';
  return {
    'id': 'b1',
    'ride': rideSummary(
      phase: phase,
      status: status == 'completed' ? 'completed' : (phase == 'in_progress' ? 'in_progress' : 'scheduled'),
      fee: fee,
    ),
    'passenger': {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null, 'rating_avg': null, 'rating_count': 0},
    'seats': 1,
    'seat_price_paise': 45000,
    'fee_total_paise': fee ? 1900 : 0,
    'currency': 'INR',
    'status': status,
    'hold_expires_at': null,
    'approval_expires_at': null,
    'cancelled_by': null,
    'cancel_reason': null,
    'paid_at': null,
    'confirmed_at': '2026-11-19T10:00:00Z',
    'closed_at': null,
    'created_at': '2026-11-19T10:00:00Z',
    'pickup': exact ? pickupJson : null,
    'drop': exact ? dropJson : null,
    'payment': null,
    'refund': null,
    'can_rate': canRate,
    'my_rating': myRating,
  };
}

/// LocationService the test drives: [push] a fix; counts listeners.
class FakeLocation implements LocationService {
  FakeLocation({this.permission = LocPermission.whileInUse});
  LocPermission permission;
  final _ctl = StreamController<GeoFix>.broadcast();
  int listens = 0;
  bool get listening => _ctl.hasListener;

  @override
  Future<LocPermission> request({required bool always}) async => permission;
  @override
  Future<GeoFix?> current() async => null;
  @override
  Stream<GeoFix> watch() {
    listens++;
    return _ctl.stream;
  }

  void push(double lat, double lng) => _ctl.add(GeoFix(point: GeoPoint(lat, lng), accuracy: 6, recordedAt: DateTime.now().toUtc()));
}

/// The real app against [api], a fake /ws and [location]; opens [path].
Future<ProviderContainer> pumpTrip(
  WidgetTester tester,
  FakeApi api,
  String path, {
  List<FakeSocket>? sockets,
  FakeLocation? location,
}) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = tripContainer(api, sockets ?? [], location: location);
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  c.read(routerProvider).push(path);
  await tester.pumpAndSettle();
  return c;
}
