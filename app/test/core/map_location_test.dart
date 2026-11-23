import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_exception.dart';
import 'package:sahyatri/core/auth/session.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/location/owner_tracker.dart';
import 'package:sahyatri/core/map/app_map.dart';
import 'package:sahyatri/core/map/geo.dart';
import 'package:sahyatri/core/map/map_placeholder.dart';
import 'package:sahyatri/core/map/open_in_maps.dart';

GeoFix fix(int i) => GeoFix(point: GeoPoint(18.5 + i / 1000, 73.8), recordedAt: DateTime.utc(2026, 11, 19, 10, 0, i));

class _FakeLocation implements LocationService {
  _FakeLocation(this.perm);
  LocPermission perm;
  @override
  Future<LocPermission> request({required bool always}) async => perm;
  @override
  Future<GeoFix?> current() async => null;
  @override
  Stream<GeoFix> watch() => const Stream.empty();
}

class _SlowLocation implements LocationService {
  _SlowLocation(this.answer);
  final Future<LocPermission> answer;
  @override
  Future<LocPermission> request({required bool always}) => answer;
  @override
  Future<GeoFix?> current() async => null;
  @override
  Stream<GeoFix> watch() => const Stream.empty();
}

class _FakeSession extends SessionController {
  @override
  AuthStatus build() => AuthStatus.signedIn;
  void endSession() => state = AuthStatus.signedOut;
}

void main() {
  group('geo', () {
    test('polyline round trip of a real route snippet', () {
      final pts = decodePolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');
      expect(pts.first, const GeoPoint(38.5, -120.2));
    });
    test('malformed polyline keeps the clean prefix and does not throw', () {
      expect(decodePolyline('_p~iF~ps|U_'), hasLength(1));
      expect(decodePolyline(''), isEmpty);
    });
    test('Open in Maps URL', () {
      expect(mapsUrl(const GeoPoint(18.5204, 73.8567)).toString(),
          'https://www.google.com/maps/search/?api=1&query=18.5204,73.8567');
    });
    test('distance is zero for the same point', () {
      expect(distanceMeters(const GeoPoint(18.5, 73.8), const GeoPoint(18.5, 73.8)), 0);
    });
  });

  group('GeoFix json', () {
    test('toJson uses the LocationPoint contract keys, UTC time, omits nulls', () {
      final f = GeoFix(
        point: const GeoPoint(18.5, 73.8),
        accuracy: 5,
        speed: 12.5,
        heading: 90,
        recordedAt: DateTime.utc(2026, 11, 19, 10),
      );
      expect(f.toJson(), {
        'lat': 18.5,
        'lng': 73.8,
        'accuracy_m': 5.0,
        'speed_mps': 12.5,
        'heading_deg': 90.0,
        'recorded_at': '2026-11-19T10:00:00.000Z',
      });
      expect(fix(0).toJson().keys, ['lat', 'lng', 'recorded_at']);
    });
    test('fromJson reads a LivePoint with nulls', () {
      final f = GeoFix.fromJson({
        'lat': 18,
        'lng': 73.5,
        'accuracy_m': null,
        'speed_mps': 3,
        'heading_deg': null,
        'recorded_at': '2026-11-19T10:00:00Z',
      });
      expect(f.point, const GeoPoint(18, 73.5));
      expect(f.speed, 3);
      expect(f.accuracy, isNull);
      expect(f.recordedAt, DateTime.utc(2026, 11, 19, 10));
    });
  });

  group('trimmed route line (contract 6a12169)', () {
    // Pune -> Mumbai with first and last ~1.5 km cut; area markers sit beyond both ends of the line.
    const origin = GeoPoint(18.5204, 73.8567), dest = GeoPoint(19.0760, 72.8777);
    const trimmed = MapRoute(id: 'r', points: [GeoPoint(18.530, 73.845), GeoPoint(18.80, 73.40), GeoPoint(19.066, 72.890)]);
    const markers = [
      MapMarker(id: 'o', point: origin, kind: MapMarkerKind.origin, label: 'Pune'),
      MapMarker(id: 'd', point: dest, kind: MapMarkerKind.destination, label: 'Mumbai'),
    ];

    test('markers are off the line ends (the case being tested)', () {
      expect(distanceMeters(origin, trimmed.points.first), greaterThan(1000));
      expect(distanceMeters(dest, trimmed.points.last), greaterThan(1000));
      expect(boundsOf(trimmed.points)!.contains(origin), isFalse);
    });

    test('fit points (Google camera and placeholder) cover every route point and every marker', () {
      final b = boundsOf(mapFitPoints(const [trimmed], markers))!;
      for (final p in [...trimmed.points, origin, dest]) {
        expect(b.contains(p), isTrue, reason: '$p');
      }
      expect(b.south, origin.lat);
      expect(b.north, dest.lat);
      expect(b.west, dest.lng);
      expect(b.east, origin.lng);
    });

    test('placeholder projects every route point and marker inside the padded box', () {
      for (final size in const [Size(360, 220), Size(400, 800), Size(800, 200)]) {
        final proj = SchematicProjection.fit(size, mapFitPoints(const [trimmed], markers));
        const pad = SchematicProjection.pad;
        for (final p in [...trimmed.points, origin, dest]) {
          final o = proj.toScreen(p);
          expect(o.dx, inInclusiveRange(pad - 1e-6, size.width - pad + 1e-6), reason: '$p in $size');
          expect(o.dy, inInclusiveRange(pad - 1e-6, size.height - pad + 1e-6), reason: '$p in $size');
        }
      }
    });

    testWidgets('AppMap renders a trimmed line with area markers without error', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: AppMap(height: 240, routes: [trimmed], markers: markers)),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text('Map preview'), findsOneWidget);
    });
  });

  group('MapPlaceholder', () {
    testWidgets('tapping a route line reports its id; tapping empty space does not', (tester) async {
      final taps = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: AppMap(
                height: 300,
                routes: const [
                  // Horizontal line through the middle; vertical line on the left.
                  MapRoute(id: 'h', points: [GeoPoint(18.5, 73.0), GeoPoint(18.5, 74.0)]),
                  MapRoute(id: 'v', points: [GeoPoint(18.0, 73.0), GeoPoint(19.0, 73.0)], selected: false),
                ],
                onRouteTap: taps.add,
              ),
            ),
          ),
        ),
      ));
      final box = tester.getRect(find.byType(AppMap));
      await tester.tapAt(box.center.translate(60, 0)); // on h, away from v
      await tester.tapAt(Offset(box.right - 34, box.top + 40)); // empty corner
      await tester.tapAt(Offset(box.left + box.width / 2 - 1000, 0) + Offset(0, box.top + 50)); // off-map
      expect(taps, ['h']);
    });

    testWidgets('fills a bounded parent when no height is given and draws a single point', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: AppMap(markers: [MapMarker(id: 'me', point: GeoPoint(18.5, 73.8), kind: MapMarkerKind.me, label: 'You')]),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(AppMap)).height, 600);
      expect(find.text('Map preview'), findsOneWidget);
    });

    testWidgets('unbounded parent gets a 220 px map', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ListView(children: const [AppMap()])),
      ));
      expect(tester.getSize(find.byType(AppMap)).height, 220);
    });
  });

  group('OwnerTracker', () {
    late StreamController<GeoFix> src;
    late List<List<GeoFix>> sent;
    setUp(() {
      src = StreamController<GeoFix>.broadcast();
      sent = [];
    });

    OwnerTracker tracker(LocPermission perm) => OwnerTracker(
          requestAlways: () async => perm,
          fixes: () => src.stream,
          flushEvery: const Duration(seconds: 15),
          maxBatch: 3,
        );

    test('refused permission: start returns false and nothing runs', () async {
      final t = tracker(LocPermission.denied);
      expect(await t.start('r1', (id, b) async => sent.add(b)), isFalse);
      expect(t.activeRideId, isNull);
      expect(src.hasListener, isFalse);
      expect(await tracker(LocPermission.serviceOff).start('r1', (id, b) async {}), isFalse);
    });

    test('batches by size and by timer, retries after a failure, stops on TrackingEnded', () {
      fakeAsync((fa) {
        final t = tracker(LocPermission.always);
        var fail = false, ended = false;
        final ids = <String>[];
        t.start('r1', (id, b) async {
          ids.add(id);
          if (ended) throw TrackingEnded();
          if (fail) throw Exception('offline');
          sent.add(b);
        });
        fa.flushMicrotasks();
        expect(t.activeRideId, 'r1');

        for (var i = 0; i < 3; i++) {
          src.add(fix(i));
        }
        fa.flushMicrotasks();
        expect(sent, hasLength(1)); // batch full at 3
        expect(sent[0].map((f) => f.recordedAt.second), [0, 1, 2]);

        src.add(fix(3));
        fa.flushMicrotasks();
        expect(sent, hasLength(1));
        fa.elapse(const Duration(seconds: 15)); // timer flush
        expect(sent, hasLength(2));
        expect(sent[1].single.recordedAt.second, 3);

        fail = true;
        src.add(fix(4));
        fa.elapse(const Duration(seconds: 15));
        expect(sent, hasLength(2)); // failed, kept
        fail = false;
        fa.elapse(const Duration(seconds: 15));
        expect(sent[2].single.recordedAt.second, 4); // retried

        ended = true;
        src.add(fix(5));
        fa.elapse(const Duration(seconds: 15));
        expect(t.activeRideId, isNull);
        expect(src.hasListener, isFalse);
        expect(ids.toSet(), {'r1'});
      });
    });

    test('whileInUse is accepted; stop clears; starting another ride switches', () async {
      final t = tracker(LocPermission.whileInUse);
      expect(await t.start('r1', (id, b) async {}), isTrue);
      expect(await t.start('r2', (id, b) async {}), isTrue);
      expect(t.activeRideId, 'r2');
      await t.stop();
      expect(t.activeRideId, isNull);
      expect(src.hasListener, isFalse);
    });

    test('provider stops the tracker on sign-out', () async {
      final c = ProviderContainer(overrides: [
        sessionProvider.overrideWith(_FakeSession.new),
        locationServiceProvider.overrideWithValue(_FakeLocation(LocPermission.always)),
        ownerFixSourceProvider.overrideWithValue(() => src.stream),
      ]);
      addTearDown(c.dispose);
      c.read(sessionProvider);
      final t = c.read(ownerTrackerProvider);
      expect(await t.start('r1', (id, b) async => sent.add(b)), isTrue);
      expect(src.hasListener, isTrue);
      (c.read(sessionProvider.notifier) as _FakeSession).endSession();
      await Future<void>.delayed(Duration.zero);
      expect(t.activeRideId, isNull);
      expect(src.hasListener, isFalse);
    });
  });

  group('OwnerTracker start/stop races (review 1)', () {
    // Each fixes() call gets its own controller, so leaked listeners are visible.
    late List<StreamController<GeoFix>> streams;
    late Completer<LocPermission> perm;
    setUp(() {
      streams = [];
      perm = Completer<LocPermission>();
    });
    OwnerTracker tracker() => OwnerTracker(
          requestAlways: () => perm.future,
          fixes: () {
            final c = StreamController<GeoFix>();
            streams.add(c);
            return c.stream;
          },
        );
    int listening() => streams.where((c) => c.hasListener).length;

    test('two overlapping starts: only the last runs, one listener, stop leaves none', () async {
      final t = tracker();
      final a = t.start('r1', (id, b) async {});
      final b = t.start('r2', (id, b) async {});
      perm.complete(LocPermission.always);
      expect(await a, isFalse);
      expect(await b, isTrue);
      expect(t.activeRideId, 'r2');
      expect(listening(), 1);
      await t.stop();
      expect(listening(), 0);
    });

    test('same ride started twice while the first is pending: both true, one listener', () async {
      final t = tracker();
      final a = t.start('r1', (id, b) async {});
      final b = t.start('r1', (id, b) async {});
      perm.complete(LocPermission.always);
      expect(await a, isTrue);
      expect(await b, isTrue);
      expect(listening(), 1);
      await t.stop();
      expect(listening(), 0);
    });

    test('start immediately followed by stop never begins tracking', () async {
      final t = tracker();
      final a = t.start('r1', (id, b) async {});
      final s = t.stop();
      perm.complete(LocPermission.always);
      await s;
      expect(await a, isFalse);
      expect(t.activeRideId, isNull);
      expect(streams, isEmpty);
    });

    test('stop after the permission await but before tracking: nothing runs', () async {
      final t = tracker();
      perm.complete(LocPermission.always);
      final a = t.start('r1', (id, b) async {});
      await t.stop();
      expect(await a, isFalse);
      expect(listening(), 0);
    });

    test('sign-out while start is waiting for permission: tracking never begins', () async {
      final c = ProviderContainer(overrides: [
        sessionProvider.overrideWith(_FakeSession.new),
        locationServiceProvider.overrideWithValue(_SlowLocation(perm.future)),
        trackingNotificationProvider.overrideWithValue(() async => true),
        ownerFixSourceProvider.overrideWithValue(() {
          final s = StreamController<GeoFix>();
          streams.add(s);
          return s.stream;
        }),
      ]);
      addTearDown(c.dispose);
      c.read(sessionProvider);
      final t = c.read(ownerTrackerProvider);
      final a = t.start('r1', (id, b) async {});
      (c.read(sessionProvider.notifier) as _FakeSession).endSession();
      await Future<void>.delayed(Duration.zero);
      perm.complete(LocPermission.always);
      expect(await a, isFalse);
      expect(t.activeRideId, isNull);
      expect(listening(), 0);
    });
  });

  group('OwnerTracker upload pacing (review 2)', () {
    late StreamController<GeoFix> src;
    setUp(() => src = StreamController<GeoFix>.broadcast());
    OwnerTracker tracker() => OwnerTracker(requestAlways: () async => LocPermission.always, fixes: () => src.stream);

    /// Feeds one fix per [every] for [span] and returns the fake-clock times of upload attempts.
    List<Duration> run(FixUploader Function(List<Duration> at, FakeAsync fa) uploader,
        {Duration every = const Duration(milliseconds: 500), Duration span = const Duration(minutes: 3)}) {
      final at = <Duration>[];
      fakeAsync((fa) {
        final t = tracker();
        t.start('r1', uploader(at, fa));
        fa.flushMicrotasks();
        var i = 0;
        while (fa.elapsed < span) {
          src.add(fix(i++ % 60));
          fa.elapse(every);
        }
        t.stop();
      });
      return at;
    }

    void expectGapsAtLeast(List<Duration> at, Duration gap) {
      for (var i = 1; i < at.length; i++) {
        expect(at[i] - at[i - 1], greaterThanOrEqualTo(gap), reason: 'attempts $at');
      }
    }

    test('fast fixes with uploads succeeding: full batches go out at most every 5 s (12/min)', () {
      // 10 fixes/s for 3 min: a full batch on almost every fix, so only the gap limits posts.
      final at = run((at, fa) => (id, b) async {
            at.add(fa.elapsed);
            expect(b.length, lessThanOrEqualTo(20));
          }, every: const Duration(milliseconds: 100));
      expectGapsAtLeast(at, const Duration(seconds: 5));
      expect(at.length, inInclusiveRange(34, 36)); // ~12/min, not hundreds
    });

    test('full buffer while offline: no retry on every fix, backoff doubles 15/30/60/120 s', () {
      final at = run((at, fa) => (id, b) async {
            at.add(fa.elapsed);
            throw const NetworkError();
          }, span: const Duration(minutes: 5));
      expect(at.length, lessThanOrEqualTo(6), reason: 'attempts $at');
      final gaps = [for (var i = 1; i < at.length; i++) (at[i] - at[i - 1]).inSeconds];
      expect(gaps.take(4), [15, 30, 60, 120]);
    });

    test('429 waits a minute; RetryLater waits what it says', () {
      final rl = run((at, fa) => (id, b) async {
            at.add(fa.elapsed);
            throw const ApiError(status: 429, code: 'rate_limited', message: 'slow down');
          });
      expectGapsAtLeast(rl, const Duration(seconds: 60));
      final ra = run((at, fa) => (id, b) async {
            at.add(fa.elapsed);
            throw const RetryLater(Duration(seconds: 42));
          });
      expect({for (var i = 1; i < ra.length; i++) (ra[i] - ra[i - 1]).inSeconds}, {42});
    });

    test('recovers after errors: kept fixes go out and pacing returns to normal', () {
      var fail = true;
      final sent = <GeoFix>[];
      final at = run((at, fa) => (id, b) async {
            at.add(fa.elapsed);
            if (fail) {
              if (at.length == 3) fail = false;
              throw const NetworkError();
            }
            sent.addAll(b);
          });
      expect(sent, isNotEmpty);
      expectGapsAtLeast(at, const Duration(seconds: 5));
    });
  });

  group('OwnerTracker rejected batches (deep review 1)', () {
    test('a 422 batch is dropped and later fixes go out; 0,0 fixes are never queued', () {
      fakeAsync((fa) {
        final src = StreamController<GeoFix>.broadcast();
        final t = OwnerTracker(requestAlways: () async => LocPermission.always, fixes: () => src.stream, maxBatch: 3);
        final sent = <List<GeoFix>>[];
        var attempts = 0;
        t.start('r1', (id, b) async {
          attempts++;
          if (attempts == 1) throw const ApiError(status: 422, code: 'validation', message: 'bad point');
          sent.add(b);
        });
        fa.flushMicrotasks();
        for (var i = 0; i < 3; i++) {
          src.add(fix(i));
        }
        fa.flushMicrotasks();
        expect(attempts, 1); // rejected
        src.add(GeoFix(point: const GeoPoint(0, 0), recordedAt: DateTime.utc(2026, 11, 19, 10)));
        for (var i = 3; i < 6; i++) {
          src.add(fix(i));
        }
        fa.elapse(const Duration(seconds: 5)); // min gap, not a backoff
        expect(sent, hasLength(1));
        expect(sent.single.map((f) => f.recordedAt.second), [3, 4, 5]); // old batch dropped, no 0,0
        expect(t.activeRideId, 'r1');
        t.stop();
      });
    });
  });

  group('iOS Always upgrade (review 3)', () {
    const native = MethodChannel('sahyatri/location');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<String> geoCalls;
    late int status; // geolocator: 0 denied, 1 deniedForever, 2 whileInUse, 3 always

    setUp(() {
      geoCalls = [];
      status = 2;
      Future<Object?> geo(MethodCall c) async {
        geoCalls.add(c.method);
        return switch (c.method) {
          'isLocationServiceEnabled' => true,
          'checkPermission' || 'requestPermission' => status,
          _ => null,
        };
      }

      for (final name in ['flutter.baseflow.com/geolocator', 'flutter.baseflow.com/geolocator_apple']) {
        messenger.setMockMethodCallHandler(MethodChannel(name), geo);
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      for (final name in ['flutter.baseflow.com/geolocator', 'flutter.baseflow.com/geolocator_apple', 'sahyatri/location']) {
        messenger.setMockMethodCallHandler(MethodChannel(name), null);
      }
    });

    test('While Using -> native Always prompt -> granted', () async {
      final asked = <String>[];
      messenger.setMockMethodCallHandler(native, (c) async {
        asked.add(c.method);
        return 'always';
      });
      expect(await GeolocatorLocationService().request(always: true), LocPermission.always);
      expect(asked, ['requestAlways']);
      expect(geoCalls, isNot(contains('requestPermission'))); // geolocator would no-op here
    });

    test('While Using -> user keeps While Using: reported as whileInUse, not always', () async {
      messenger.setMockMethodCallHandler(native, (c) async => 'whileInUse');
      expect(await GeolocatorLocationService().request(always: true), LocPermission.whileInUse);
    });

    test('no native handler or no answer: whileInUse, bounded', () async {
      expect(await requestIosAlwaysUpgrade(), LocPermission.whileInUse); // MissingPluginException
      messenger.setMockMethodCallHandler(native, (c) => Completer<Object?>().future);
      expect(await requestIosAlwaysUpgrade(timeout: const Duration(milliseconds: 20)), LocPermission.whileInUse);
    });

    test('Android never asks for background location: While Using is final, one prompt only', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var nativeAsked = false;
      messenger.setMockMethodCallHandler(native, (c) async => nativeAsked = true);
      // Already While Using: no prompt at all (before: a second requestPermission = background ask).
      expect(await GeolocatorLocationService().request(always: true), LocPermission.whileInUse);
      expect(geoCalls, isNot(contains('requestPermission')));
      // Fresh install: exactly one prompt (foreground), granted While Using.
      geoCalls.clear();
      var prompts = 0;
      messenger.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async {
        geoCalls.add(c.method);
        if (c.method == 'isLocationServiceEnabled') return true;
        if (c.method == 'checkPermission') return 0;
        if (c.method == 'requestPermission') return ++prompts == 1 ? 2 : 3; // a 2nd ask would say always
        return null;
      });
      expect(await GeolocatorLocationService().request(always: true), LocPermission.whileInUse);
      expect(geoCalls.where((m) => m == 'requestPermission'), hasLength(1));
      expect(nativeAsked, isFalse);
    });

    test('Android manifest does not declare background location', () {
      final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(m, isNot(contains('ACCESS_BACKGROUND_LOCATION')));
      expect(m, contains('android.permission.FOREGROUND_SERVICE_LOCATION'));
    });

    test('tracker reports the While Using refusal through permission', () async {
      final t = OwnerTracker(requestAlways: () async => LocPermission.whileInUse, fixes: () => const Stream.empty());
      expect(await t.start('r1', (id, b) async {}), isTrue);
      expect(t.permission, LocPermission.whileInUse);
      await t.stop();
    });
  });

  group('tracking notification ask (item 5)', () {
    const channel = MethodChannel('sahyatri/notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('channel that never answers: start still completes after the bound, tracking runs', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (c) => Completer<Object?>().future);
      fakeAsync((fa) {
        final src = StreamController<GeoFix>.broadcast();
        final c = ProviderContainer(overrides: [
          sessionProvider.overrideWith(_FakeSession.new),
          locationServiceProvider.overrideWithValue(_FakeLocation(LocPermission.always)),
          ownerFixSourceProvider.overrideWithValue(() => src.stream),
        ]);
        bool? ok;
        c.read(ownerTrackerProvider).start('r1', (id, b) async {}).then((v) => ok = v);
        fa.elapse(const Duration(seconds: 29));
        expect(ok, isNull);
        fa.elapse(const Duration(seconds: 2));
        expect(ok, isTrue);
        expect(src.hasListener, isTrue);
        c.dispose();
        fa.flushMicrotasks();
      });
    });

    test('the ask is injectable: override runs instead of the channel', () async {
      var asked = 0;
      final src = StreamController<GeoFix>.broadcast();
      final c = ProviderContainer(overrides: [
        sessionProvider.overrideWith(_FakeSession.new),
        locationServiceProvider.overrideWithValue(_FakeLocation(LocPermission.whileInUse)),
        ownerFixSourceProvider.overrideWithValue(() => src.stream),
        trackingNotificationProvider.overrideWithValue(() async {
          asked++;
          return false;
        }),
      ]);
      addTearDown(c.dispose);
      expect(await c.read(ownerTrackerProvider).start('r1', (id, b) async {}), isTrue);
      expect(asked, 1);
    });

    test('not asked when location is refused', () async {
      var asked = 0;
      final c = ProviderContainer(overrides: [
        sessionProvider.overrideWith(_FakeSession.new),
        locationServiceProvider.overrideWithValue(_FakeLocation(LocPermission.denied)),
        trackingNotificationProvider.overrideWithValue(() async => ++asked > 0),
      ]);
      addTearDown(c.dispose);
      expect(await c.read(ownerTrackerProvider).start('r1', (id, b) async {}), isFalse);
      expect(asked, 0);
    });
  });
}
