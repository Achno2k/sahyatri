import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../map/geo.dart';

/// One location reading.
class GeoFix {
  const GeoFix({required this.point, required this.recordedAt, this.accuracy, this.speed, this.heading});

  final GeoPoint point;
  final double? accuracy, speed, heading;
  final DateTime recordedAt;

  factory GeoFix.fromPosition(Position p) => GeoFix(
        point: GeoPoint(p.latitude, p.longitude),
        accuracy: p.accuracy,
        // Platforms report "unknown" as negative (iOS) or 0 with no accuracy.
        speed: p.speed < 0 ? null : p.speed,
        heading: p.heading < 0 ? null : p.heading,
        recordedAt: p.timestamp,
      );

  /// Body shape for `POST /rides/{id}/location {points:[…]}`.
  Map<String, Object?> toJson() => {
        'lat': point.lat,
        'lng': point.lng,
        'accuracy': ?accuracy,
        'speed': ?speed,
        'heading': ?heading,
        'recorded_at': recordedAt.toUtc().toIso8601String(),
      };
}

enum LocPermission { denied, deniedForever, whileInUse, always, serviceOff }

abstract class LocationService {
  /// Asks for location permission (Always when [always]) and reports what the user granted.
  Future<LocPermission> request({required bool always});

  /// One fix, or null when unavailable (no permission, service off, timeout).
  Future<GeoFix?> current();

  /// Foreground updates while listened to (passenger pickup screen). Cancel to stop.
  Stream<GeoFix> watch();
}

final locationServiceProvider = Provider<LocationService>((ref) => GeolocatorLocationService());

LocPermission _map(LocationPermission p) => switch (p) {
      LocationPermission.always => LocPermission.always,
      LocationPermission.whileInUse => LocPermission.whileInUse,
      LocationPermission.deniedForever => LocPermission.deniedForever,
      LocationPermission.denied || LocationPermission.unableToDetermine => LocPermission.denied,
    };

class GeolocatorLocationService implements LocationService {
  @override
  Future<LocPermission> request({required bool always}) async {
    if (!await Geolocator.isLocationServiceEnabled()) return LocPermission.serviceOff;
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied || p == LocationPermission.unableToDetermine) {
      p = await Geolocator.requestPermission();
    }
    // Upgrading to Always is a second prompt (iOS) or the settings page (Android 11+).
    if (always && p == LocationPermission.whileInUse) {
      p = await Geolocator.requestPermission();
    }
    return _map(p);
  }

  @override
  Future<GeoFix?> current() async {
    try {
      final p = await Geolocator.checkPermission();
      if (p != LocationPermission.whileInUse && p != LocationPermission.always) return null;
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15)),
      );
      return GeoFix.fromPosition(pos);
    } catch (_) {
      final last = await Geolocator.getLastKnownPosition().catchError((_) => null);
      return last == null ? null : GeoFix.fromPosition(last);
    }
  }

  @override
  Stream<GeoFix> watch() => Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 10),
      ).map(GeoFix.fromPosition);
}
