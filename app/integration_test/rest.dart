// The other role, driven over REST from inside an integration test (contract: be-trip docs/api/openapi.yaml).
// Dev backend: OTP_DEV_MODE=true (code 123456), PLACES_DEV_MODE=true, BOOKING_FEE_ENABLED=false.
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:sahyatri/core/config.dart';
import 'package:uuid/uuid.dart';

typedef Json = Map<String, dynamic>;

/// India date (IST), as GET /search/rides wants it.
String indiaDate([DateTime? t]) {
  final d = (t ?? DateTime.now()).toUtc().add(const Duration(hours: 5, minutes: 30));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// [p] moved [north] and [east] metres.
Json offset(Json p, {double north = 0, double east = 0}) {
  final lat = (p['lat'] as num).toDouble(), lng = (p['lng'] as num).toDouble();
  return {'lat': lat + north / 111320, 'lng': lng + east / (111320 * cos(lat * pi / 180))};
}

/// A point [f] of the way from [a] to [b] (0..1).
Json between(Json a, Json b, double f) {
  num v(Json p, String k) => p[k] as num;
  return {'lat': v(a, 'lat') + (v(b, 'lat') - v(a, 'lat')) * f, 'lng': v(a, 'lng') + (v(b, 'lng') - v(a, 'lng')) * f};
}

Json point(Json p) => {
      'lat': p['lat'],
      'lng': p['lng'],
      'accuracy_m': 8.0,
      'speed_mps': 12.0,
      'heading_deg': 90.0,
      'recorded_at': DateTime.now().toUtc().toIso8601String(),
    };

class RestUser {
  RestUser._(this.dio, this.name);
  final Dio dio;
  final String name;

  static Dio _dio() => Dio(BaseOptions(
        baseUrl: apiBaseUrl,
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        contentType: 'application/json',
      ));

  /// New user: OTP sign-in with the dev code, then name and gender (onboarded).
  static Future<RestUser> signUp(String phoneDigits, String name, String gender) async {
    final dio = _dio();
    final phone = '+91$phoneDigits';
    await dio.post('/auth/otp/send', data: {'phone': phone});
    final auth = (await dio.post('/auth/otp/verify', data: {'phone': phone, 'code': '123456', 'platform': 'android'})).data as Json;
    dio.options.headers['Authorization'] = 'Bearer ${auth['access_token']}';
    await dio.patch('/me', data: {'name': name, 'gender': gender});
    return RestUser._(dio, name);
  }

  Future<Json> get(String path, [Map<String, dynamic>? q]) async => (await _call(() => dio.get(path, queryParameters: q))).data as Json;

  /// null for an empty (204) body.
  Future<Json?> post(String path, [Object? body, Map<String, dynamic>? headers]) async {
    final data = (await _call(() => dio.post(path, data: body ?? {}, options: Options(headers: headers)))).data;
    return data is Json ? data : null;
  }

  /// Dio errors with the server's error body, so a failed step says why.
  Future<Response<dynamic>> _call(Future<Response<dynamic>> Function() f) async {
    try {
      return await f();
    } on DioException catch (e) {
      throw StateError('${e.requestOptions.method} ${e.requestOptions.path} -> ${e.response?.statusCode} ${e.response?.data}');
    }
  }

  // ---- places, vehicles, rides

  Future<Json> city(String name) async {
    final items = (await get('/places/autocomplete', {'q': name}))['items'] as List;
    return items.cast<Json>().firstWhere((p) => p['name'] == name);
  }

  Future<List<Json>> nearby(Json p) async => ((await get('/places/nearby', {'lat': p['lat'], 'lng': p['lng']}))['items'] as List).cast<Json>();

  Future<List<Json>> routes(Json from, Json to) async => ((await post('/places/route', {
        'from': {'lat': from['lat'], 'lng': from['lng']},
        'to': {'lat': to['lat'], 'lng': to['lng']},
      }))!['items'] as List)
          .cast<Json>();

  Future<Json> addVehicle(String plate) async =>
      (await post('/vehicles', {'make': 'Maruti', 'model': 'Dzire', 'color': 'White', 'plate': plate, 'passenger_seats': 4}))!;

  /// Publishes [from] -> [to] with the nearest pickup and drop spots and the route at [routeIndex].
  Future<({Json ride, Json pickup, Json drop})> publish({
    required String vehicleId,
    required String from,
    required String to,
    required DateTime departAt,
    int pricePaise = 45000,
    String mode = 'instant',
    int routeIndex = 1,
  }) async {
    final o = await city(from), d = await city(to);
    final pickup = (await nearby(o)).first, drop = (await nearby(d)).first;
    final rs = await routes(pickup, drop);
    final route = rs[min(routeIndex, rs.length - 1)];
    Json meet(Json s, String note) => {'name': s['name'], 'address': s['address'], 'lat': s['lat'], 'lng': s['lng'], 'note': note};
    final ride = (await post('/rides', {
      'vehicle_id': vehicleId,
      'origin': {'name': o['name'], 'lat': o['lat'], 'lng': o['lng']},
      'destination': {'name': d['name'], 'lat': d['lat'], 'lng': d['lng']},
      'pickup': meet(pickup, 'By the main gate'),
      'drop': meet(drop, ''),
      'route_id': route['route_id'],
      'depart_at': departAt.toUtc().toIso8601String(),
      'seats_total': 3,
      'price_paise': pricePaise,
      'booking_mode': mode,
      'note': 'Small boot, AC car',
    }))!;
    return (ride: ride, pickup: pickup, drop: drop);
  }

  /// Today's (IST) rides from [from] to [to] by a driver named [driver].
  Future<Json?> findRide(String from, String to, String driver) async {
    final o = await city(from), d = await city(to);
    final items = (await get('/search/rides', {
      'from_lat': o['lat'],
      'from_lng': o['lng'],
      'to_lat': d['lat'],
      'to_lng': d['lng'],
      'date': indiaDate(),
    }))['items'] as List;
    return items.cast<Json>().where((r) => (r['driver'] as Json)['name'] == driver).firstOrNull;
  }

  Future<Json> config() => get('/config');

  Future<Json> book(String rideId, {int seats = 1}) async =>
      (await post('/rides/$rideId/bookings', {'seats': seats}, {'Idempotency-Key': const Uuid().v4()}))!;

  Future<Json> booking(String id) => get('/bookings/$id');

  // ---- trip

  Future<Json> heading(String rideId) async => (await post('/rides/$rideId/heading'))!;
  Future<Json> start(String rideId) async => (await post('/rides/$rideId/start'))!;
  Future<Json> end(String rideId) async => (await post('/rides/$rideId/end'))!;
  Future<Json> live(String rideId) => get('/rides/$rideId/live');

  /// Owner: one point now (POST /rides/{id}/location).
  Future<int> driveAt(String rideId, Json p) async => (await post('/rides/$rideId/location', {'points': [point(p)]}))!['accepted'] as int;

  /// Passenger: own position (POST /bookings/{id}/location).
  Future<void> shareAt(String bookingId, Json p) => post('/bookings/$bookingId/location', point(p));

  Future<Json> signal(String bookingId, String kind) async =>
      (await post('/bookings/$bookingId/signal', {'kind': kind, 'client_msg_id': const Uuid().v4()}))!;

  Future<void> rate(String bookingId, int stars) => post('/bookings/$bookingId/rating', {'stars': stars});

  /// Driver: the bookings on own ride.
  Future<List<Json>> rideBookings(String rideId) async => ((await get('/rides/$rideId/bookings'))['items'] as List).cast<Json>();
}
