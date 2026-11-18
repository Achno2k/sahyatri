import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../auth/session.dart';
import 'location_service.dart';

/// Sends a batch of fixes for a ride (`POST /rides/{id}/location`). Throw [TrackingEnded] when
/// the server says the ride is no longer trackable (ended, not driver); the tracker then stops.
typedef FixUploader = Future<void> Function(String rideId, List<GeoFix> batch);

class TrackingEnded implements Exception {}

/// Owner's location from "Heading to pickup" to "End trip", screen on or off.
/// Android: geolocator foreground service with a persistent notification.
/// iOS: background location updates (UIBackgroundModes location), Always permission asked.
/// Fixes are buffered and uploaded every [flushEvery] or every [maxBatch] fixes; failed uploads
/// are retried on the next flush (oldest dropped past [maxBuffer]).
class OwnerTracker {
  OwnerTracker({
    required Future<LocPermission> Function() requestAlways,
    Stream<GeoFix> Function()? fixes,
    this.flushEvery = const Duration(seconds: 15),
    this.maxBatch = 20,
    this.maxBuffer = 500,
  })  : _requestAlways = requestAlways,
        _fixes = fixes ?? backgroundFixes;

  final Future<LocPermission> Function() _requestAlways;
  final Stream<GeoFix> Function() _fixes;
  final Duration flushEvery;
  final int maxBatch, maxBuffer;

  String? _rideId;
  FixUploader? _upload;
  StreamSubscription<GeoFix>? _sub;
  Timer? _timer;
  final _buffer = <GeoFix>[];
  bool _flushing = false;
  int _gen = 0;

  String? get activeRideId => _rideId;

  /// Starts tracking [rideId]. False when location permission is refused or location is off.
  /// While-in-use is accepted: tracking started in the foreground keeps running in the background
  /// on both platforms (foreground service / background updates), Always just makes it sturdier.
  Future<bool> start(String rideId, FixUploader upload) async {
    if (_rideId == rideId) {
      _upload = upload;
      return true;
    }
    await stop();
    final gen = _gen;
    final perm = await _requestAlways();
    if (gen != _gen) return false; // stop() or another start() meanwhile
    if (perm != LocPermission.always && perm != LocPermission.whileInUse) return false;
    _rideId = rideId;
    _upload = upload;
    _sub = _fixes().listen(_onFix, onError: (Object _) {}, cancelOnError: false);
    _timer = Timer.periodic(flushEvery, (_) => _flush());
    return true;
  }

  Future<void> stop() async {
    _gen++;
    _rideId = null;
    _upload = null;
    _timer?.cancel();
    _timer = null;
    final sub = _sub;
    _sub = null;
    _buffer.clear();
    await sub?.cancel();
  }

  void _onFix(GeoFix f) {
    _buffer.add(f);
    if (_buffer.length > maxBuffer) _buffer.removeRange(0, _buffer.length - maxBuffer);
    if (_buffer.length >= maxBatch) _flush();
  }

  Future<void> _flush() async {
    final ride = _rideId, upload = _upload;
    if (_flushing || ride == null || upload == null || _buffer.isEmpty) return;
    _flushing = true;
    final gen = _gen;
    final batch = List<GeoFix>.of(_buffer.take(maxBatch));
    try {
      await upload(ride, batch);
      if (gen == _gen) {
        // Drop exactly what was sent; the buffer may have been trimmed from the front meanwhile.
        _buffer.removeWhere((f) => batch.any((b) => identical(b, f)));
      }
    } on TrackingEnded {
      if (gen == _gen) await stop();
    } catch (_) {
      // Offline or server error: keep the fixes for the next flush.
    } finally {
      _flushing = false;
    }
  }

  /// Background-capable geolocator stream (foreground service on Android, background updates on iOS).
  static Stream<GeoFix> backgroundFixes() {
    final LocationSettings settings = switch (defaultTargetPlatform) {
      TargetPlatform.android => AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 15,
          intervalDuration: const Duration(seconds: 5),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Sharing your trip location',
            notificationText: 'Confirmed passengers see where you are until you end the trip.',
            notificationIcon: AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
            enableWakeLock: true,
            setOngoing: true,
          ),
        ),
      TargetPlatform.iOS => AppleSettings(
          accuracy: LocationAccuracy.high,
          activityType: ActivityType.automotiveNavigation,
          distanceFilter: 15,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: true,
          allowBackgroundLocationUpdates: true,
        ),
      _ => const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 15),
    };
    return Geolocator.getPositionStream(locationSettings: settings).map(GeoFix.fromPosition);
  }
}

/// Android 13+: asks for POST_NOTIFICATIONS so the persistent "sharing your location"
/// notification is visible. No-op elsewhere (and in tests).
Future<void> requestTrackingNotification() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await const MethodChannel('sahyatri/notifications').invokeMethod<bool>('request');
  } catch (_) {
    // Missing on older builds / tests: the service still runs, only the notification is hidden.
  }
}

/// Where the tracker's fixes come from; tests override with a fake stream.
final ownerFixSourceProvider = Provider<Stream<GeoFix> Function()>((ref) => OwnerTracker.backgroundFixes);

/// App-wide tracker. Stops itself when the session ends (sign-out or expiry).
final ownerTrackerProvider = Provider<OwnerTracker>((ref) {
  final t = OwnerTracker(
    requestAlways: () async {
      final p = await ref.read(locationServiceProvider).request(always: true);
      // Before the service starts, or its notification stays hidden. Denied still tracks.
      if (p == LocPermission.always || p == LocPermission.whileInUse) await requestTrackingNotification();
      return p;
    },
    fixes: ref.read(ownerFixSourceProvider),
  );
  ref.listen<AuthStatus>(sessionProvider, (_, next) {
    if (next == AuthStatus.signedOut) t.stop();
  });
  ref.onDispose(t.stop);
  return t;
});
