import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../api/api_exception.dart';
import '../auth/session.dart';
import 'location_service.dart';

/// Sends a batch of fixes for a ride (`POST /rides/{id}/location`). Throw [TrackingEnded] when
/// the server says the ride is no longer trackable (ended, not driver); the tracker then stops.
/// Throw [RetryLater] to say when the next attempt may go (e.g. a 429's Retry-After).
typedef FixUploader = Future<void> Function(String rideId, List<GeoFix> batch);

class TrackingEnded implements Exception {}

/// Upload refused for now; the tracker waits [after] before trying again.
class RetryLater implements Exception {
  const RetryLater(this.after);
  final Duration after;
}

/// Owner's location from "Heading to pickup" to "End trip", screen on or off.
/// Android: geolocator foreground service (type location) with a persistent notification, While
/// Using permission only (no ACCESS_BACKGROUND_LOCATION).
/// iOS: background location updates (UIBackgroundModes location), Always permission asked.
/// Fixes are buffered and uploaded every [flushEvery], or as soon as [maxBatch] are waiting, but
/// never more often than [minGap] (the server allows 12 posts a minute). A failed upload keeps the
/// fixes and backs off (doubling from [flushEvery] up to [maxBackoff]; Retry-After when known).
class OwnerTracker {
  OwnerTracker({
    required Future<LocPermission> Function() requestAlways,
    Stream<GeoFix> Function()? fixes,
    this.flushEvery = const Duration(seconds: 15),
    this.minGap = const Duration(seconds: 5),
    this.maxBackoff = const Duration(minutes: 5),
    this.maxBatch = 20,
    this.maxBuffer = 500,
  })  : _requestAlways = requestAlways,
        _fixes = fixes ?? backgroundFixes;

  final Future<LocPermission> Function() _requestAlways;
  final Stream<GeoFix> Function() _fixes;
  final Duration flushEvery, minGap, maxBackoff;
  final int maxBatch, maxBuffer;

  String? _rideId;
  FixUploader? _upload;
  StreamSubscription<GeoFix>? _sub;
  Timer? _next; // next scheduled upload
  Timer? _hold; // no upload before this fires (rate limit / backoff)
  final _buffer = <GeoFix>[];
  bool _flushing = false;
  int _failures = 0;
  LocPermission? _permission;

  /// Bumped by every start and stop; work begun under an older value is abandoned.
  int _gen = 0;
  String? _pendingRide;
  Future<bool>? _pending;

  String? get activeRideId => _rideId;

  /// What the last start was granted. [LocPermission.whileInUse] means the user declined Always:
  /// tracking still runs (started in the foreground it continues with the screen off), but the UI
  /// may point them to Settings.
  LocPermission? get permission => _permission;

  /// Starts tracking [rideId]. False when location permission is refused or location is off, or
  /// when a later [start] or [stop] superseded this call. While-in-use is accepted (see [permission]).
  Future<bool> start(String rideId, FixUploader upload) {
    if (_rideId == rideId) {
      _upload = upload;
      return Future.value(true);
    }
    if (_pendingRide == rideId && _pending != null) {
      _upload = upload;
      return _pending!;
    }
    final gen = ++_gen; // reserved before any await, so a later start/stop always wins
    _upload = upload;
    _pendingRide = rideId;
    final f = _start(gen, rideId);
    _pending = f;
    return f.whenComplete(() {
      if (identical(_pending, f)) {
        _pending = null;
        _pendingRide = null;
      }
    });
  }

  Future<bool> _start(int gen, String rideId) async {
    await _teardown();
    if (gen != _gen) return false;
    final perm = await _requestAlways();
    if (gen != _gen) return false; // stop() or another start() meanwhile
    _permission = perm;
    if (perm != LocPermission.always && perm != LocPermission.whileInUse) return false;
    _rideId = rideId;
    _sub = _fixes().listen(_onFix, onError: (Object _) {}, cancelOnError: false);
    _schedule(flushEvery);
    return true;
  }

  Future<void> stop() {
    _gen++;
    _pending = null;
    _pendingRide = null;
    _upload = null;
    return _teardown();
  }

  Future<void> _teardown() async {
    _rideId = null;
    _next?.cancel();
    _next = null;
    _hold?.cancel();
    _hold = null;
    _failures = 0;
    _flushing = false; // an upload still in flight belongs to the old generation
    _buffer.clear();
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
  }

  void _onFix(GeoFix f) {
    if (f.point.lat == 0 && f.point.lng == 0) return; // no-fix placeholder; the server rejects it
    _buffer.add(f);
    if (_buffer.length > maxBuffer) _buffer.removeRange(0, _buffer.length - maxBuffer);
    if (_buffer.length >= maxBatch) _flush();
  }

  void _schedule(Duration next, {Duration? hold}) {
    _next?.cancel();
    _next = Timer(next, _flush);
    _hold?.cancel();
    _hold = hold == null
        ? null
        : Timer(hold, () {
            _hold = null;
            // Due now if the batch is full, or if the scheduled upload already fired while held.
            if (_buffer.length >= maxBatch || !(_next?.isActive ?? false)) _flush();
          });
  }

  Future<void> _flush() async {
    final ride = _rideId, upload = _upload;
    if (_flushing || _hold != null || ride == null || upload == null) return;
    if (_buffer.isEmpty) {
      _schedule(flushEvery);
      return;
    }
    _flushing = true;
    final gen = _gen;
    final batch = List<GeoFix>.of(_buffer.take(maxBatch));
    // Nothing else goes out until this attempt settles and the gap after it has passed.
    _next?.cancel();
    _next = null;
    try {
      await upload(ride, batch);
      if (gen != _gen) return;
      // Drop exactly what was sent; the buffer may have been trimmed from the front meanwhile.
      _buffer.removeWhere((f) => batch.any((b) => identical(b, f)));
      _failures = 0;
      _schedule(flushEvery, hold: minGap);
    } on TrackingEnded {
      if (gen == _gen) await stop();
    } catch (e) {
      if (gen != _gen) return;
      if (_rejected(e)) {
        // The server will never take this batch (e.g. 422 for one bad point): drop it, carry on.
        _buffer.removeWhere((f) => batch.any((b) => identical(b, f)));
        _failures = 0;
        _schedule(flushEvery, hold: minGap);
        return;
      }
      // Offline, rate limited or server error: keep the fixes and wait before the next try.
      final wait = _backoff(e);
      _schedule(wait, hold: wait);
    } finally {
      if (gen == _gen) _flushing = false;
    }
  }

  /// A 4xx that retrying cannot fix. 401 (session ends, sign-out stops us), 408, 409 and 429 are
  /// retried; 409 tracking_off arrives as [TrackingEnded].
  static bool _rejected(Object e) =>
      e is ApiError && e.status >= 400 && e.status < 500 && !const {401, 408, 409, 429}.contains(e.status);

  Duration _backoff(Object e) {
    _failures++;
    final Duration wait;
    if (e is RetryLater) {
      wait = e.after;
    } else if (e is ApiError && e.status == 429) {
      wait = const Duration(minutes: 1); // the limit is per minute; Retry-After is not exposed here
    } else {
      wait = flushEvery * math.pow(2, math.min(_failures - 1, 10)).toInt();
    }
    if (wait < minGap) return minGap;
    return wait > maxBackoff ? maxBackoff : wait;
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
/// notification is visible. True when granted. No answer within [timeout] (no handler, as in
/// tests, or the dialog left open) counts as not granted; tracking starts either way.
Future<bool> requestTrackingNotification({Duration timeout = const Duration(seconds: 30)}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    final r = await const MethodChannel('sahyatri/notifications')
        .invokeMethod<bool>('request')
        .timeout(timeout, onTimeout: () => false);
    return r ?? false;
  } catch (_) {
    // Missing on older builds: the service still runs, only the notification is hidden.
    return false;
  }
}

/// The notification ask run before tracking starts; tests override it (e.g. `() async => true`).
final trackingNotificationProvider = Provider<Future<bool> Function()>((ref) => requestTrackingNotification);

/// Where the tracker's fixes come from; tests override with a fake stream.
final ownerFixSourceProvider = Provider<Stream<GeoFix> Function()>((ref) => OwnerTracker.backgroundFixes);

/// App-wide tracker. Stops itself when the session ends (sign-out or expiry).
final ownerTrackerProvider = Provider<OwnerTracker>((ref) {
  final t = OwnerTracker(
    requestAlways: () async {
      final p = await ref.read(locationServiceProvider).request(always: true);
      // Before the service starts, or its notification stays hidden. Denied still tracks.
      if (p == LocPermission.always || p == LocPermission.whileInUse) await ref.read(trackingNotificationProvider)();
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
