import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/features/inbox/data/chat_socket.dart';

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
}

/// Overrides that make every /ws connection a [FakeSocket] collected in [sockets].
List<Override> socketOverride(List<FakeSocket> sockets) => [
  socketConnectorProvider.overrideWithValue((_) {
    final s = FakeSocket();
    sockets.add(s);
    return s;
  }),
];

ProviderContainer tripContainer(FakeApi api, List<FakeSocket> sockets) {
  FlutterSecureStorage.setMockInitialValues({'access_token': 'a1', 'refresh_token': 'r1'});
  return ProviderContainer(
    overrides: [
      apiClientProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api)),
      ...socketOverride(sockets),
    ],
  );
}
