import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
