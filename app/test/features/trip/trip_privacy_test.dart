import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/router.dart';
import 'package:sahyatri/features/trip/data/trip_repo.dart';
import 'package:sahyatri/features/trip/presentation/trip_map.dart';
import 'package:sahyatri/main.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';
import '../search/search_test.dart' as search;
import 'trip_fixtures.dart';

// Review fixes: own location only while pickup is really in front, exact spots dropped once access
// is lost, booking follows trip phase over /ws, fee/refund copy follows the live fee switch.

const toBackground = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
const toForeground = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

void lifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final s in states) {
    tester.binding.handleAppLifecycleStateChanged(s);
  }
}

FakeApi api({String Function()? status, String Function()? phase, bool fee = false, Map<String, FakeHandler> extra = const {}}) =>
    FakeApi({
      'GET /me': (_) => (200, meJson()),
      'GET /config': (_) => (200, {'booking_fee_enabled': fee}),
      'GET /conversations': (_) => (200, {'items': []}),
      'GET /bookings/b1': (_) => (200, bookingJson(status: status?.call() ?? 'confirmed', phase: phase?.call() ?? 'heading')),
      'GET /rides/r1/live': (_) => (200, liveJson(phase: phase?.call() ?? 'heading', point: true)),
      'POST /bookings/b1/location': (_) => (204, null),
      ...extra,
    });

/// Location whose permission answer the test releases.
class SlowPermission extends FakeLocation {
  final answer = Completer<LocPermission>();
  @override
  Future<LocPermission> request({required bool always}) => answer.future;
}

/// Answers [permission] and counts the asks.
class CountingLocation extends FakeLocation {
  CountingLocation(LocPermission p) : super(permission: p);
  int asks = 0;
  @override
  Future<LocPermission> request({required bool always}) async {
    asks++;
    return permission;
  }
}

/// The real app, then `go(path)` (tab branches as on a phone).
Future<ProviderContainer> goTrip(WidgetTester tester, FakeApi api, String path, {List<FakeSocket>? sockets, FakeLocation? location}) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = tripContainer(api, sockets ?? [], location: location);
  addTearDown(c.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  c.read(routerProvider).go(path);
  await tester.pumpAndSettle();
  return c;
}

const pickupPath = '/rides/booking/b1/pickup';

void main() {
  group('pickup shares own location only while in front', () {
    testWidgets('another tab stops sharing; back on the tab resumes it', (tester) async {
      final location = FakeLocation();
      final a = api();
      await goTrip(tester, a, pickupPath, location: location);
      expect(location.listening, isTrue);

      await tester.tap(navLabel('Search'));
      await tester.pumpAndSettle();
      expect(location.listening, isFalse);
      location.push(18.56, 73.80);
      await tester.pumpAndSettle();
      expect(a.count('POST /bookings/b1/location'), 0);

      await tester.tap(navLabel('Your rides'));
      await tester.pumpAndSettle();
      expect(find.text('Arjun Mehta is on the way'), findsOneWidget);
      expect(location.listening, isTrue);
      location.push(18.56, 73.80);
      await tester.pumpAndSettle();
      expect(a.count('POST /bookings/b1/location'), 1);
    });

    testWidgets('a screen pushed on top stops sharing until it is popped', (tester) async {
      final location = FakeLocation();
      final a = api();
      final c = await goTrip(tester, a, pickupPath, location: location);
      c.read(routerProvider).push('/rides/booking/b1');
      await tester.pumpAndSettle();
      expect(location.listening, isFalse);
      c.read(routerProvider).pop();
      await tester.pumpAndSettle();
      expect(location.listening, isTrue);
    });

    testWidgets('permission answered after going to background does not start sharing', (tester) async {
      final location = SlowPermission();
      final a = api();
      await goTrip(tester, a, pickupPath, location: location);
      lifecycle(tester, toBackground);
      await tester.pump();
      location.answer.complete(LocPermission.whileInUse);
      await tester.pumpAndSettle();
      expect(location.listening, isFalse);
      location.push(18.56, 73.80);
      await tester.pumpAndSettle();
      expect(a.count('POST /bookings/b1/location'), 0);

      lifecycle(tester, toForeground);
      await tester.pumpAndSettle();
      expect(location.listening, isTrue);
    });

    testWidgets('permission answered after leaving the tab does not start sharing', (tester) async {
      final location = SlowPermission();
      await goTrip(tester, api(), pickupPath, location: location);
      await tester.tap(navLabel('Search'));
      await tester.pumpAndSettle();
      location.answer.complete(LocPermission.whileInUse);
      await tester.pumpAndSettle();
      expect(location.listening, isFalse);
    });
  });

  testWidgets('pickup: a denial is not asked again on resume; "Share my location" asks', (tester) async {
    final location = CountingLocation(LocPermission.denied);
    await goTrip(tester, api(), pickupPath, location: location);
    expect(location.asks, 1);
    for (var i = 0; i < 2; i++) {
      // Android: the permission dialog makes the app inactive; closing it resumes it.
      lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
    }
    expect(location.asks, 1);
    expect(location.listening, isFalse);

    location.permission = LocPermission.whileInUse;
    await tester.tap(find.text('Share my location'));
    await tester.pumpAndSettle();
    expect(location.asks, 2);
    expect(location.listening, isTrue);
    expect(find.text('Share my location'), findsNothing);
  });

  testWidgets('pickup: location denied forever, the button opens the app settings', (tester) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const channels = ['flutter.baseflow.com/geolocator', 'flutter.baseflow.com/geolocator_apple'];
    for (final n in channels) {
      messenger.setMockMethodCallHandler(MethodChannel(n), (c) async {
        calls.add(c.method);
        return true;
      });
    }
    addTearDown(() {
      for (final n in channels) {
        messenger.setMockMethodCallHandler(MethodChannel(n), null);
      }
    });
    final location = CountingLocation(LocPermission.deniedForever);
    await goTrip(tester, api(), pickupPath, location: location);
    expect(find.textContaining('Allow it in settings'), findsOneWidget);
    expect(find.text('Share my location'), findsNothing);
    await tester.tap(find.text('Open settings to share location'));
    await tester.pumpAndSettle();
    expect(calls, contains('openAppSettings'));
    expect(location.asks, 1); // no new permission prompt
  });

  testWidgets('pickup: trip start arriving during the first live load is not lost', (tester) async {
    var n = 0;
    var phase = 'heading';
    final first = Completer<(int, Object?)>();
    final location = FakeLocation();
    final sockets = <FakeSocket>[];
    final a = api(
      phase: () => phase,
      extra: {
        'GET /rides/r1/live': (_) => ++n == 1 ? first.future : (200, liveJson(phase: phase, point: true)),
      },
    );
    await goTrip(tester, a, '/rides/booking/b1', sockets: sockets, location: location);
    await tester.tap(find.text('Track owner'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    phase = 'in_progress';
    sockets.last.push(rideTrip('in_progress'));
    await tester.pump();
    first.complete((200, liveJson(phase: 'heading', point: true))); // served just before the start
    await tester.pumpAndSettle();
    expect(find.text('Live · on route with Arjun Mehta'), findsOneWidget);
    location.push(18.56, 73.80);
    await tester.pumpAndSettle();
    expect(a.count('POST /bookings/b1/location'), 0);
  });

  group('exact spots go once access is lost', () {
    testWidgets('ride cancelled during pickup: exact spot, Open in Maps and sharing gone; booking reloaded', (tester) async {
      var status = 'confirmed';
      var cancelled = false;
      final location = FakeLocation();
      final sockets = <FakeSocket>[];
      final a = api(
        status: () => status,
        extra: {
          'GET /rides/r1/live': (_) => cancelled ? (404, envelope('not_found', 'Not found')) : (200, liveJson(phase: 'heading', point: true)),
        },
      );
      await goTrip(tester, a, pickupPath, sockets: sockets, location: location);
      expect(find.text('HP Petrol Pump, Baner'), findsOneWidget);
      final bookingLoads = a.count('GET /bookings/b1');

      cancelled = true;
      status = 'cancelled';
      sockets.last.push(rideTrip('cancelled'));
      await tester.pumpAndSettle();
      expect(find.text('This ride was cancelled.'), findsOneWidget);
      expect(find.text('HP Petrol Pump, Baner'), findsNothing);
      expect(find.text('Open in Maps'), findsNothing);
      expect(location.listening, isFalse);
      expect(a.count('GET /bookings/b1'), greaterThan(bookingLoads));
    });

    testWidgets('live refused (404) on a refresh drops the snapshot', (tester) async {
      var refused = false;
      final sockets = <FakeSocket>[];
      final a = api(
        extra: {
          'GET /rides/r1/live': (_) => refused ? (404, envelope('not_found', 'Not found')) : (200, liveJson(phase: 'heading', point: true)),
        },
      );
      await goTrip(tester, a, pickupPath, sockets: sockets, location: FakeLocation());
      refused = true;
      sockets.last.push(rideTrip('heading')); // phase event → reload
      await tester.pumpAndSettle();
      expect(find.text("Live tracking isn't available for this booking."), findsOneWidget);
      expect(find.text('HP Petrol Pump, Baner'), findsNothing);
    });

    test('a transient failure keeps the last good snapshot', () async {
      var fail = false;
      final a = FakeApi({
        'GET /rides/r1/live': (_) => fail ? (500, envelope('internal', 'Oops')) : (200, liveJson(phase: 'heading', point: true)),
      });
      final sockets = <FakeSocket>[];
      final c = tripContainer(a, sockets);
      addTearDown(c.dispose);
      final sub = c.listen(liveTripProvider('r1'), (_, _) {}, fireImmediately: true);
      await pumpEventQueue();
      fail = true;
      sockets.last.push(rideTrip('heading'));
      await pumpEventQueue();
      final v = sub.read();
      expect(v.hasError, isFalse);
      expect(v.value!.pickup!.name, 'HP Petrol Pump, Baner');
    });

    testWidgets('ride detail: back from a cancelled booking, the exact spots are gone', (tester) async {
      var status = 'confirmed';
      final a = api(
        status: () => status,
        phase: () => 'not_started',
        extra: {
          'GET /rides/r1': (_) => (
            200,
            {
              ...search.ride(),
              'pickup': status == 'confirmed' ? pickupJson : null,
              'drop': status == 'confirmed' ? dropJson : null,
              'my_booking': {'id': 'b1', 'status': status},
            },
          ),
          'POST /bookings/b1/cancel': (_) {
            status = 'cancelled';
            return (200, bookingJson(status: status));
          },
        },
      );
      final c = await pumpTrip(tester, a, '/search/ride/r1');
      expect(tester.widget<TripMap>(find.byType(TripMap)).pickup, isNotNull);
      await tester.tap(find.text('View booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel booking'));
      await tester.pumpAndSettle();
      c.read(routerProvider).pop();
      await tester.pumpAndSettle();
      final map = tester.widget<TripMap>(find.byType(TripMap));
      expect((map.pickup, map.drop), (null, null));
      expect(find.text('The exact spot unlocks after your seat is confirmed.'), findsOneWidget);
      expect(a.count('GET /rides/r1'), 2);
    });
  });

  testWidgets('ride detail: while the reload after cancel is pending, the cached full route line is hidden too', (tester) async {
    var status = 'confirmed';
    var loads = 0;
    final reload = Completer<(int, Object?)>();
    final a = api(
      status: () => status,
      phase: () => 'not_started',
      extra: {
        'GET /rides/r1': (_) {
          if (++loads > 1) return reload.future;
          return (
            200,
            {
              ...search.ride(),
              'route_polyline': routeLine,
              'pickup': pickupJson,
              'drop': dropJson,
              'my_booking': {'id': 'b1', 'status': status},
            },
          );
        },
        'POST /bookings/b1/cancel': (_) {
          status = 'cancelled';
          return (200, bookingJson(status: status));
        },
      },
    );
    final c = await pumpTrip(tester, a, '/search/ride/r1');
    expect(tester.widget<TripMap>(find.byType(TripMap)).polyline, routeLine);
    await tester.tap(find.text('View booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel booking'));
    await tester.pumpAndSettle();
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    var map = tester.widget<TripMap>(find.byType(TripMap));
    expect((map.polyline, map.pickup, map.drop), (null, null, null));

    const trimmed = '_ulLnnqC_mqNvxq`@';
    reload.complete((
      200,
      {
        ...search.ride(),
        'route_polyline': trimmed,
        'pickup': null,
        'drop': null,
        'my_booking': {'id': 'b1', 'status': status},
      },
    ));
    await tester.pumpAndSettle();
    map = tester.widget<TripMap>(find.byType(TripMap));
    expect((map.polyline, map.pickup, map.drop), (trimmed, null, null)); // drawn as sent, nothing joined
  });

  testWidgets('booking: after cancel, the exact spot is gone while the reload is pending', (tester) async {
    var status = 'confirmed';
    final reload = Completer<(int, Object?)>();
    final a = api(
      status: () => status,
      phase: () => 'not_started',
      extra: {
        'GET /bookings/b1': (_) => status == 'cancelled' ? reload.future : (200, bookingJson(status: status)),
        'POST /bookings/b1/cancel': (_) {
          status = 'cancelled';
          return (200, bookingJson(status: status));
        },
      },
    );
    await goTrip(tester, a, '/rides/booking/b1');
    expect(find.text('PICKUP SPOT'), findsOneWidget);
    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel booking'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(status, 'cancelled');
    expect(find.text('PICKUP SPOT'), findsNothing);
    expect(find.text('Open in Maps'), findsNothing);
    reload.complete((200, bookingJson(status: 'cancelled')));
    await tester.pumpAndSettle();
    expect(find.text('PICKUP SPOT'), findsNothing);
    expect(find.text('Cancelled'), findsOneWidget);
  });

  testWidgets('booking left open: owner heads to pickup → Track owner appears; stops listening when closed', (tester) async {
    var phase = 'not_started';
    final sockets = <FakeSocket>[];
    final a = api(phase: () => phase);
    final c = await pumpTrip(tester, a, '/rides/booking/b1', sockets: sockets);
    expect(find.text('Track owner'), findsNothing);
    expect(sockets, isNotEmpty);

    phase = 'heading';
    sockets.last.push(rideTrip('heading'));
    await tester.pumpAndSettle();
    expect(find.text('Track owner'), findsOneWidget);

    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    expect(sockets.last.closed, isTrue); // nothing else holds /ws: the screen let go of it
  });

  group('fee switch', () {
    Map<String, Object?> paidBooking() => {
      ...bookingJson(fee: true, phase: 'not_started'),
      'refund': {'amount_paise': 1900},
    };

    testWidgets('off: a stored fee-on booking shows no fee, refund or fee cancel copy', (tester) async {
      final a = api(extra: {'GET /bookings/b1': (_) => (200, paidBooking())});
      await pumpTrip(tester, a, '/rides/booking/b1');
      expect(find.textContaining(RegExp(r'\bfee\b|refund', caseSensitive: false)), findsNothing);
      await tester.tap(find.text('Cancel booking'));
      await tester.pumpAndSettle();
      expect(find.text('Your seat will be released and Arjun Mehta will be told.'), findsOneWidget);
      expect(a.count('GET /config'), greaterThan(0));
    });

    testWidgets('on: the same booking keeps fee, refund and refund cancel copy', (tester) async {
      final a = api(fee: true, extra: {'GET /bookings/b1': (_) => (200, paidBooking())});
      await pumpTrip(tester, a, '/rides/booking/b1');
      expect(find.text('Booking fee paid in app: ₹19'), findsOneWidget);
      expect(find.text('Refund: ₹19'), findsOneWidget);
      await tester.tap(find.text('Cancel booking'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Full refund of the booking fee'), findsOneWidget);
    });

    testWidgets('off: an awaiting_payment booking opens the booking, not checkout', (tester) async {
      final a = api(
        status: () => 'awaiting_payment',
        extra: {
          'GET /rides/r1': (_) => (
            200,
            {
              ...search.ride(),
              'my_booking': {'id': 'b1', 'status': 'awaiting_payment'},
            },
          ),
        },
      );
      await pumpTrip(tester, a, '/search/ride/r1');
      expect(find.text('Continue to payment'), findsNothing);
      await tester.tap(find.text('View booking'));
      await tester.pumpAndSettle();
      expect(find.text('Your booking'), findsOneWidget);
    });

    testWidgets('off: the pay route has no checkout', (tester) async {
      final a = api(status: () => 'awaiting_payment');
      await pumpTrip(tester, a, '/search/booking/b1/pay');
      expect(find.text('No payment is needed in the app.'), findsOneWidget);
      expect(find.text('Pay the booking fee'), findsNothing);
    });

    testWidgets('on but still loading when Book answers awaiting_payment: waits for it, then checkout', (tester) async {
      final config = Completer<(int, Object?)>();
      final a = api(
        extra: {
          'GET /config': (_) => config.future,
          'GET /rides/r1': (_) => (200, search.ride()),
          'POST /rides/r1/bookings': (_) => (201, search.booking('awaiting_payment')),
          'GET /bookings/b1': (_) => (200, search.booking('awaiting_payment')),
        },
      );
      await pumpTrip(tester, a, '/search/ride/r1');
      await tester.tap(find.text('Book 1 seat'));
      await tester.pumpAndSettle();
      expect(find.text('Your booking'), findsNothing);
      config.complete((200, {'booking_fee_enabled': true}));
      await tester.pumpAndSettle();
      expect(find.text('Pay (test) ₹19'), findsOneWidget);
      expect(find.text('Your booking'), findsNothing);
    });

    testWidgets('failed config read counts as off: awaiting_payment opens the booking', (tester) async {
      final a = api(
        extra: {
          'GET /config': (_) => (500, envelope('internal', 'Oops')),
          'GET /rides/r1': (_) => (200, search.ride()),
          'POST /rides/r1/bookings': (_) => (201, search.booking('awaiting_payment')),
          'GET /bookings/b1': (_) => (200, search.booking('awaiting_payment')),
        },
      );
      await pumpTrip(tester, a, '/search/ride/r1');
      await tester.tap(find.text('Book 1 seat'));
      await tester.pumpAndSettle();
      expect(find.text('Your booking'), findsOneWidget);
    });

    testWidgets('re-read on resume: switched off while in background hides the fee', (tester) async {
      var enabled = true;
      final a = api(
        extra: {
          'GET /rides/r1': (_) => (200, search.ride()),
          'GET /config': (_) => (200, {'booking_fee_enabled': enabled}),
        },
      );
      await pumpTrip(tester, a, '/search/ride/r1');
      expect(find.text('+ ₹19 fee now'), findsOneWidget);
      enabled = false;
      lifecycle(tester, [...toBackground, ...toForeground]);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(a.count('GET /config'), 2);
      expect(find.text('+ ₹19 fee now'), findsNothing);
    });
  });
}
