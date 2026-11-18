import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/api_exception.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/location/owner_tracker.dart';
import 'package:sahyatri/core/map/geo.dart';
import 'package:sahyatri/core/router.dart';
import 'package:sahyatri/features/trip/data/trip_repo.dart';
import 'package:sahyatri/features/trip/presentation/owner_tracking.dart';
import 'package:sahyatri/main.dart';

import '../../support/app_harness.dart' show meJson, navLabel;
import '../../support/fake_api.dart';
import 'trip_fixtures.dart';

/// The owner's ride (RideSummary as the driver sees it).
Map<String, Object?> ownerRide({String phase = 'not_started', DateTime? departAt}) {
  final d = (departAt ?? DateTime.now().toUtc().add(const Duration(minutes: 10))).toIso8601String();
  return {
    ...rideSummary(phase: phase, status: phase == 'in_progress' ? 'in_progress' : (phase == 'completed' ? 'completed' : 'scheduled')),
    'depart_at': d,
    'arrive_at': d,
    'pending_requests': 0,
    'confirmed_seats': 1,
  };
}

Map<String, Object?> ownerLive({String phase = 'not_started', DateTime? departAt, bool passengers = true, bool point = false}) => {
  ...liveJson(phase: phase, status: phase == 'in_progress' ? 'in_progress' : 'scheduled'),
  'depart_at': (departAt ?? DateTime.now().toUtc().add(const Duration(minutes: 10))).toIso8601String(),
  'passengers': [
    if (passengers)
      {
        'booking_id': 'b1',
        'passenger': {'id': 'u2', 'name': 'Priya Sharma', 'photo_url': null},
        'seats': 2,
        'point': point ? {'lat': 18.5605, 'lng': 73.79, 'accuracy_m': 10, 'recorded_at': '2026-12-01T00:40:00Z'} : null,
      },
  ],
};

class Owner {
  Owner(this.c, this.sockets, this.fixes);
  final ProviderContainer c;
  final List<FakeSocket> sockets;
  final StreamController<GeoFix> fixes;
  OwnerTracker get tracker => c.read(ownerTrackerProvider);
}

/// Location whose permission answer waits until the test completes [gate].
class SlowLocation extends FakeLocation {
  final gate = Completer<LocPermission>();
  @override
  Future<LocPermission> request({required bool always}) => gate.future;
}

Future<Owner> pumpOwner(
  WidgetTester tester,
  FakeApi api, {
  String? path = '/rides/ride/r1/trip',
  LocPermission perm = LocPermission.always,
  LocationService? location,
}) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  FlutterSecureStorage.setMockInitialValues({'access_token': 'a1', 'refresh_token': 'r1'});
  // The Android POST_NOTIFICATIONS ask (MainActivity's channel) before the tracker starts.
  const notifications = MethodChannel('sahyatri/notifications');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(notifications, (_) async => true);
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(notifications, null));
  final sockets = <FakeSocket>[];
  final fixes = StreamController<GeoFix>.broadcast();
  addTearDown(fixes.close);
  final c = ProviderContainer(
    overrides: [
      apiClientProvider.overrideWith((ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api)),
      ...socketOverride(sockets),
      locationServiceProvider.overrideWithValue(location ?? FakeLocation(permission: perm)),
      ownerFixSourceProvider.overrideWithValue(() => fixes.stream),
    ],
  );
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  if (path != null) {
    c.read(routerProvider).push(path);
    await tester.pumpAndSettle();
  }
  return Owner(c, sockets, fixes);
}

Map<String, FakeHandler> base(String Function() phase, {DateTime? departAt, bool passengers = true, bool point = false}) => {
  'GET /me': (_) => (200, meJson()),
  'GET /config': (_) => (200, {'booking_fee_enabled': false}),
  'GET /conversations': (_) => (200, {'items': []}),
  'GET /rides/r1': (_) => (200, ownerRide(phase: phase(), departAt: departAt)),
  'GET /rides/r1/live': (_) => (200, ownerLive(phase: phase(), departAt: departAt, passengers: passengers, point: point)),
  'GET /rides/r1/bookings': (_) => (200, {'items': []}),
  'POST /rides/r1/location': (_) => (200, {'accepted': 1}),
};

Future<void> tapText(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(text).first);
  await tester.pumpAndSettle();
}

FilledButton filled(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is FilledButton)));

void main() {
  testWidgets('owner trip: heading waits until 30 min before departure', (tester) async {
    final later = DateTime.now().toUtc().add(const Duration(hours: 2));
    final o = await pumpOwner(tester, FakeApi(base(() => 'not_started', departAt: later)));
    expect(filled(tester, 'Heading to pickup').onPressed, isNull);
    expect(find.textContaining('Available from'), findsOneWidget);
    expect(find.textContaining('Priya Sharma'), findsOneWidget);
    expect(find.text('2 seats · Not sharing location'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: a server too_early is explained and tracking stays off', (tester) async {
    final api = FakeApi({
      ...base(() => 'not_started'),
      'POST /rides/r1/heading': (_) => (409, envelope('too_early', 'too early')),
    });
    final o = await pumpOwner(tester, api);
    await tapText(tester, 'Heading to pickup');
    expect(api.count('POST /rides/r1/heading'), 1);
    expect(find.textContaining('Too early. You can head out from'), findsOneWidget);
    expect(o.tracker.activeRideId, isNull);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: start needs a confirmed passenger; no_confirmed_bookings is explained', (tester) async {
    var none = true;
    final api = FakeApi({
      ...base(() => 'heading', passengers: false),
      'GET /rides/r1/live': (_) => (200, ownerLive(phase: 'heading', passengers: !none)),
      'POST /rides/r1/start': (_) => (409, envelope('no_confirmed_bookings', 'no bookings')),
    });
    final o = await pumpOwner(tester, api);
    expect(filled(tester, 'Start trip').onPressed, isNull);
    expect(find.text('No confirmed passengers yet.'), findsOneWidget);
    expect(find.text('You need at least one confirmed passenger to start the trip.'), findsOneWidget);

    // The list said one passenger, but they cancelled meanwhile.
    none = false;
    o.c.invalidate(liveTripProvider('r1'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Start trip');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Start trip')));
    await tester.pumpAndSettle();
    expect(api.count('POST /rides/r1/start'), 1);
    expect(find.text('You need at least one confirmed passenger to start the trip.'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: reopening a heading ride resumes the tracker; passenger positions; ride end over /ws stops it', (tester) async {
    var phase = 'heading';
    final api = FakeApi(base(() => phase, point: true));
    final o = await pumpOwner(tester, api);
    expect(o.tracker.activeRideId, 'r1');
    expect(find.text('2 seats · 60 m from pickup'), findsOneWidget);
    expect(find.textContaining('Sharing your location'), findsOneWidget);

    // A fix reaches POST /rides/{id}/location in the openapi shape.
    for (var i = 0; i < 20; i++) {
      o.fixes.add(GeoFix(point: GeoPoint(18.55 + i / 10000, 73.8), accuracy: 5, recordedAt: DateTime.now().toUtc()));
    }
    await tester.pumpAndSettle();
    expect(api.count('POST /rides/r1/location'), 1);
    final body = api.calls.lastWhere((r) => r.path == '/rides/r1/location').data as Map;
    expect((body['points'] as List).first, containsPair('accuracy_m', 5.0));

    // Passenger moves.
    o.sockets.last.push({
      'type': 'passenger_location',
      'ride_id': 'r1',
      'booking_id': 'b1',
      'passenger_id': 'u2',
      'point': {'lat': 18.56, 'lng': 73.79, 'accuracy_m': 5, 'recorded_at': '2026-12-01T00:41:00Z'},
    });
    await tester.pumpAndSettle();
    expect(find.text('2 seats · 0 m from pickup'), findsOneWidget);

    // The auto-complete job ends the ride: tracker stops.
    phase = 'completed';
    o.sockets.last.push(rideTrip('completed'));
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, isNull);
    expect(find.text('Rate your passengers'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: ride cancelled over /ws stops the tracker and says so', (tester) async {
    var phase = 'heading';
    final api = FakeApi(base(() => phase));
    final o = await pumpOwner(tester, api, path: null);
    o.c.read(routerProvider).go('/rides/ride/r1/trip'); // My ride underneath
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, 'r1');
    final rideLoads = api.count('GET /rides/r1');

    phase = 'cancelled';
    o.sockets.last.push(rideTrip('cancelled'));
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, isNull);
    expect(find.text('This ride was cancelled.'), findsOneWidget);
    expect(find.text('Start trip'), findsNothing);
    // My ride (under the trip screen) reloads the ride on the event.
    expect(api.count('GET /rides/r1'), greaterThan(rideLoads));
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());

  });

  testWidgets('owner trip: refused location permission shows clear copy and a retry', (tester) async {
    var phase = 'not_started';
    final api = FakeApi({
      ...base(() => phase),
      'POST /rides/r1/heading': (_) {
        phase = 'heading';
        return (200, ownerRide(phase: phase));
      },
    });
    final o = await pumpOwner(tester, api, perm: LocPermission.denied);
    await tapText(tester, 'Heading to pickup');
    expect(api.count('POST /rides/r1/heading'), 1);
    expect(o.tracker.activeRideId, isNull);
    expect(find.text('Location is off'), findsOneWidget);
    expect(find.textContaining("Your passengers can't see where you are"), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner entry: Your rides opens My ride for a heading ride (requests, cancel, chat); its Open trip leads on and Back returns', (tester) async {
    final api = FakeApi({
      ...base(() => 'heading'),
      'GET /me/rides': (r) => (200, {'items': r.queryParameters['tab'] == 'upcoming' ? [ownerRide(phase: 'heading')] : []}),
      'GET /me/bookings': (_) => (200, {'items': []}),
    });
    final o = await pumpOwner(tester, api, path: null);
    await tester.tap(navLabel('Your rides'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('As driver'));
    await tester.pumpAndSettle();
    await tapText(tester, 'On the way to pickup');
    expect(find.text('Your ride'), findsOneWidget); // My ride
    expect(find.text('Cancel ride'), findsOneWidget);
    expect(find.text('Start trip'), findsNothing);

    await tapText(tester, 'Open trip · on the way');
    expect(find.text('Start trip'), findsOneWidget);
    o.c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    expect(find.text('Your ride'), findsOneWidget);
    expect(find.text('Cancel ride'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: cancelling from My ride after leaving the trip screen stops the tracker', (tester) async {
    var phase = 'heading';
    final api = FakeApi({
      ...base(() => phase),
      'POST /rides/r1/cancel': (_) {
        phase = 'cancelled';
        return (200, ownerRide(phase: phase));
      },
    });
    final o = await pumpOwner(tester, api, path: null);
    final router = o.c.read(routerProvider);
    router.go('/rides/ride/r1');
    await tester.pumpAndSettle();
    router.push('/rides/ride/r1/trip');
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, 'r1');
    expect(o.fixes.hasListener, isTrue);

    // Back on My ride, the trip screen is gone. Cancel with no new fixes and no /ws event.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Start trip'), findsNothing);
    await tapText(tester, 'Cancel ride');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel ride')));
    await tester.pumpAndSettle();
    expect(api.count('POST /rides/r1/cancel'), 1);
    expect(o.tracker.activeRideId, isNull);
    expect(o.fixes.hasListener, isFalse);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  for (final fee in [false, true]) {
    testWidgets('owner: Cancel ride dialog ${fee ? 'keeps' : 'drops'} the refund copy with the fee switch ${fee ? 'on' : 'off'}', (tester) async {
      final api = FakeApi({
        ...base(() => 'heading'),
        'GET /config': (_) => (200, {'booking_fee_enabled': fee}),
      });
      final o = await pumpOwner(tester, api, path: null);
      o.c.read(routerProvider).go('/rides/ride/r1');
      await tester.pumpAndSettle();
      await tapText(tester, 'Cancel ride');
      expect(find.text('Cancel this ride?'), findsOneWidget);
      if (fee) {
        expect(find.text('Every passenger gets a full refund of their booking fee.'), findsOneWidget);
      } else {
        expect(find.textContaining(RegExp(r'\bfee\b|refund', caseSensitive: false)), findsNothing);
        expect(find.text('Passengers will be told and their seats released.'), findsOneWidget);
      }
      await tester.tap(find.text('Keep ride'));
      await tester.pumpAndSettle();
      unawaited(o.tracker.stop());
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('owner trip: ride ended over /ws with no trip or ride screen open stops the tracker', (tester) async {
    final o = await pumpOwner(tester, FakeApi(base(() => 'heading')));
    expect(o.tracker.activeRideId, 'r1');
    o.c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    expect(find.text('Start trip'), findsNothing);
    expect(o.tracker.activeRideId, 'r1'); // keeps sharing off-screen

    o.sockets.last.push(rideTrip('completed'));
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, isNull);
    expect(o.fixes.hasListener, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: permission granted after the ride was cancelled never starts tracking', (tester) async {
    var phase = 'heading';
    final location = SlowLocation();
    final o = await pumpOwner(tester, FakeApi(base(() => phase)), location: location);
    // Reopened heading ride: the tracker is waiting on the permission dialog.
    expect(o.tracker.activeRideId, isNull);
    expect(o.fixes.hasListener, isFalse);

    phase = 'cancelled';
    o.sockets.last.push(rideTrip('cancelled'));
    await tester.pumpAndSettle();
    expect(find.text('This ride was cancelled.'), findsOneWidget);

    location.gate.complete(LocPermission.always);
    await tester.pumpAndSettle();
    expect(o.tracker.activeRideId, isNull);
    expect(o.fixes.hasListener, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: a booking confirmed while the screen is open enables Start trip', (tester) async {
    var confirmed = false, second = false;
    final api = FakeApi({
      ...base(() => 'heading'),
      'GET /rides/r1/live': (_) {
        final j = ownerLive(phase: 'heading', passengers: confirmed);
        if (second) {
          (j['passengers'] as List).add({
            'booking_id': 'b2',
            'passenger': {'id': 'u3', 'name': 'Ravi Kumar', 'photo_url': null},
            'seats': 1,
            'point': {'lat': 18.5605, 'lng': 73.79, 'accuracy_m': 10, 'recorded_at': '2026-12-01T00:40:00Z'},
          });
        }
        return (200, j);
      },
    });
    final o = await pumpOwner(tester, api);
    expect(filled(tester, 'Start trip').onPressed, isNull);
    expect(find.text('No confirmed passengers yet.'), findsOneWidget);

    // Instant booking confirmed; no /ws event reaches the owner. The open screen picks it up.
    confirmed = true;
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.textContaining('Priya Sharma'), findsOneWidget);
    expect(filled(tester, 'Start trip').onPressed, isNotNull);

    // Another booking whose passenger shares location before the next reload.
    second = true;
    o.sockets.last.push({
      'type': 'passenger_location',
      'ride_id': 'r1',
      'booking_id': 'b2',
      'passenger_id': 'u3',
      'point': {'lat': 18.56, 'lng': 73.79, 'accuracy_m': 5, 'recorded_at': '2026-12-01T00:41:00Z'},
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Ravi Kumar'), findsOneWidget);
    expect(find.text('CONFIRMED PASSENGERS · 2'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: a failed first /live load shows Try again instead of throwing', (tester) async {
    var fail = true;
    final api = FakeApi({
      ...base(() => 'not_started'),
      'GET /rides/r1/live': (_) => fail ? (500, envelope('internal', 'Server hiccup')) : (200, ownerLive()),
    });
    final o = await pumpOwner(tester, api);
    expect(tester.takeException(), isNull);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Heading to pickup'), findsNothing);

    fail = false;
    await tapText(tester, 'Try again');
    expect(find.text('Heading to pickup'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: Heading, then Back before the server answers, still starts the tracker', (tester) async {
    var phase = 'not_started';
    final reply = Completer<void>();
    final api = FakeApi({
      ...base(() => phase),
      'POST /rides/r1/heading': (_) async {
        await reply.future;
        phase = 'heading';
        return (200, ownerRide(phase: phase));
      },
    });
    final o = await pumpOwner(tester, api);
    await tester.ensureVisible(find.text('Heading to pickup'));
    await tester.tap(find.text('Heading to pickup'));
    await tester.pump();
    o.c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    expect(find.text('Start trip'), findsNothing);
    expect(o.tracker.activeRideId, isNull);

    reply.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(api.count('POST /rides/r1/heading'), 1);
    expect(o.tracker.activeRideId, 'r1');
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('owner trip: Rate your passengers after the trip lands on My ride, not the screen underneath', (tester) async {
    var phase = 'in_progress';
    final o = await pumpOwner(tester, FakeApi(base(() => phase))); // opened over the home screen
    phase = 'completed';
    o.sockets.last.push(rideTrip('completed'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Rate your passengers');
    expect(find.text('Your ride'), findsOneWidget);
    expect(find.text('PASSENGERS'), findsOneWidget);
    unawaited(o.tracker.stop());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });

  test('uploader: 409 tracking_off ends tracking, other errors are kept for retry', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    var status = 409;
    final api = FakeApi({
      'POST /rides/r1/location': (_) => (status, envelope(status == 409 ? 'tracking_off' : 'internal', 'x')),
    });
    final repo = TripRepo(ApiClient(baseUrl: 'http://test/v1', tokens: TokenStore(), adapter: api));
    final up = ownerFixUploader(repo);
    final fix = GeoFix(point: const GeoPoint(18.5, 73.8), recordedAt: DateTime.now().toUtc());
    await expectLater(up('r1', [fix]), throwsA(isA<TrackingEnded>()));
    status = 500;
    await expectLater(up('r1', [fix]), throwsA(isA<ApiError>()));
  });
}
