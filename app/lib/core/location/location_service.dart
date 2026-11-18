import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
        accuracy: p.accuracy < 0 ? null : p.accuracy,
        // Platforms report "unknown" as negative (iOS) or 0 with no accuracy.
        speed: p.speed < 0 ? null : p.speed,
        heading: p.heading < 0 || p.heading > 360 ? null : p.heading,
        recordedAt: p.timestamp,
      );

  /// OpenAPI `LocationPoint` (`POST /rides/{id}/location {points:[…]}`).
  Map<String, Object?> toJson() => {
        'lat': point.lat,
        'lng': point.lng,
        'accuracy_m': ?accuracy,
        'speed_mps': ?speed,
        'heading_deg': ?heading,
        'recorded_at': recordedAt.toUtc().toIso8601String(),
      };

  /// OpenAPI `LivePoint` / `LocationPoint`.
  factory GeoFix.fromJson(Map<String, dynamic> j) => GeoFix(
        point: GeoPoint((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble()),
        accuracy: (j['accuracy_m'] as num?)?.toDouble(),
        speed: (j['speed_mps'] as num?)?.toDouble(),
        heading: (j['heading_deg'] as num?)?.toDouble(),
        recordedAt: DateTime.parse(j['recorded_at'] as String),
      );
}

enum LocPermission { denied, deniedForever, whileInUse, always, serviceOff }

abstract class LocationService {
  /// Asks for location permission and reports what the user granted. [always]: iOS also asks
  /// for Always; Android never asks for background location (foreground service instead).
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

/// iOS only, called with While Using granted: shows the system "Change to Always Allow" prompt
/// (`requestAlwaysAuthorization`, native in AppDelegate). iOS shows it at most once; after that,
/// or when the user keeps While Using, this returns [LocPermission.whileInUse]. No answer within
/// [timeout] or no handler also counts as While Using. [openLocationSettings] is the way back.
Future<LocPermission> requestIosAlwaysUpgrade({Duration timeout = const Duration(seconds: 60)}) async {
  try {
    final r = await const MethodChannel('sahyatri/location')
        .invokeMethod<String>('requestAlways')
        .timeout(timeout, onTimeout: () => null);
    return switch (r) {
      'always' => LocPermission.always,
      'denied' => LocPermission.denied,
      'deniedForever' => LocPermission.deniedForever,
      _ => LocPermission.whileInUse,
    };
  } catch (_) {
    return LocPermission.whileInUse;
  }
}

/// App settings, where the user can switch location to Always.
Future<bool> openLocationSettings() => Geolocator.openAppSettings();

class GeolocatorLocationService implements LocationService {
  @override
  Future<LocPermission> request({required bool always}) async {
    if (!await Geolocator.isLocationServiceEnabled()) return LocPermission.serviceOff;
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied || p == LocationPermission.unableToDetermine) {
      p = await Geolocator.requestPermission();
    }
    // iOS: geolocator never asks again once While Using is granted, so the Always upgrade prompt is
    // asked natively. Android stays at While Using: the owner tracker's location-type foreground
    // service keeps fixes coming with the screen off, so no background location is requested.
    if (always && p == LocationPermission.whileInUse && defaultTargetPlatform == TargetPlatform.iOS) {
      return requestIosAlwaysUpgrade();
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
