import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/location/location_service.dart';
import 'package:sahyatri/core/map/map_placeholder.dart';
import 'package:sahyatri/core/router.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';
import 'trip_fixtures.dart';

final feeText = RegExp(r'\bfee\b|refund', caseSensitive: false);

FakeApi tripApi({required String Function() phase, String Function()? status, Map<String, FakeHandler> extra = const {}}) => FakeApi({
  'GET /me': (_) => (200, meJson()),
  'GET /config': (_) => (200, {'booking_fee_enabled': false}),
  'GET /conversations': (_) => (200, {'items': []}),
  'GET /bookings/b1': (_) => (200, bookingJson(status: status?.call() ?? 'confirmed', phase: phase())),
  'GET /rides/r1/live': (_) =>
      (200, liveJson(phase: phase(), point: phase() != 'not_started', status: phase() == 'completed' ? 'completed' : 'scheduled')),
  ...extra,
});

void main() {
  testWidgets('booking: Track owner shows only once the owner is heading, and opens the pickup screen', (tester) async {
    var phase = 'not_started';
    final location = FakeLocation();
    final api = tripApi(phase: () => phase);
    final c = await pumpTrip(tester, api, '/rides/booking/b1', location: location);
    expect(find.text('Track owner'), findsNothing);
    expect(find.textContaining('once they are on the way'), findsOneWidget);
    expect(find.text('Open in Maps'), findsOneWidget);
    expect(find.textContaining(feeText), findsNothing);

    phase = 'heading'; // reopened later
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    c.read(routerProvider).push('/rides/booking/b1');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Track owner'));
    await tester.pumpAndSettle();
    expect(find.text('Arjun Mehta is on the way'), findsOneWidget);
  });

  testWidgets('booking: fee-on booking keeps the fee line and refund copy', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'GET /config': (_) => (200, {'booking_fee_enabled': true}),
      'GET /bookings/b1': (_) => (200, bookingJson(fee: true)),
    });
    await pumpTrip(tester, api, '/rides/booking/b1');
    expect(find.text('Booking fee paid in app: ₹19'), findsOneWidget);
    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Full refund of the booking fee'), findsOneWidget);
  });

  testWidgets('booking: fee-off cancel has no refund copy', (tester) async {
    final api = FakeApi({'GET /me': (_) => (200, meJson()), 'GET /bookings/b1': (_) => (200, bookingJson())});
    await pumpTrip(tester, api, '/rides/booking/b1');
    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    expect(find.text('Your seat will be released and Arjun Mehta will be told.'), findsOneWidget);
    expect(find.textContaining(feeText), findsNothing);
  });

  testWidgets('pickup: car, distance and ETA, signals, own location only while open and in front', (tester) async {
    final location = FakeLocation();
    final api = tripApi(
      phase: () => 'heading',
      extra: {'POST /bookings/b1/signal': (_) => (201, {}), 'POST /bookings/b1/location': (_) => (204, null)},
    );
    final sockets = <FakeSocket>[];
    await pumpTrip(tester, api, '/rides/booking/b1/pickup', location: location, sockets: sockets);

    expect(find.byType(MapPlaceholder), findsOneWidget);
    expect(find.text('Arjun Mehta is on the way'), findsOneWidget);
    expect(find.text('7 min'), findsOneWidget); // eta_s 420 to pickup
    expect(find.text('FROM PICKUP'), findsOneWidget);
    expect(location.listening, isTrue);

    location.push(18.56, 73.80);
    await tester.pumpAndSettle();
    expect(find.text('FROM YOU'), findsOneWidget);
    expect(api.count('POST /bookings/b1/location'), 1);
    location.push(18.561, 73.801); // inside the 10 s gap: not sent
    await tester.pumpAndSettle();
    expect(api.count('POST /bookings/b1/location'), 1);

    sockets.last.push(rideLocation(18.558, 73.80, eta: 45));
    await tester.pumpAndSettle();
    expect(find.text('Arjun Mehta is almost there'), findsOneWidget);
    expect(find.text('1 min'), findsOneWidget);

    await tester.tap(find.text("I'm here"));
    await tester.pumpAndSettle();
    final sent = api.calls.lastWhere((r) => r.path == '/bookings/b1/signal').data as Map;
    expect(sent['kind'], 'here');
    expect(sent['client_msg_id'], isNotEmpty);
    expect(find.text('Sent “I\'m here” to Arjun Mehta.'), findsOneWidget);
    await tester.tap(find.text('Running late'));
    await tester.pumpAndSettle();
    expect((api.calls.lastWhere((r) => r.path == '/bookings/b1/signal').data as Map)['kind'], 'late');

    // App to background: stop; back: start again.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(location.listening, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(location.listening, isTrue);

    // Leaving the screen stops sharing.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(location.listening, isFalse);
  });

  testWidgets('pickup: no location permission still shows the car and says so', (tester) async {
    final location = FakeLocation(permission: LocPermission.denied);
    await pumpTrip(tester, tripApi(phase: () => 'heading'), '/rides/booking/b1/pickup', location: location);
    expect(location.listens, 0);
    expect(find.textContaining("can't see where you are"), findsOneWidget);
    expect(find.text('7 min'), findsOneWidget);
  });

  testWidgets('trip start moves pickup to live trip; arrival updates live; end → Arrived → rating', (tester) async {
    var phase = 'heading';
    var status = 'confirmed';
    Map<String, Object?>? rating;
    final location = FakeLocation();
    final sockets = <FakeSocket>[];
    final api = tripApi(
      phase: () => phase,
      status: () => status,
      extra: {
        'POST /bookings/b1/location': (_) => (204, null),
        'GET /bookings/b1': (_) =>
            (200, bookingJson(status: status, phase: phase, canRate: status == 'completed' && rating == null, myRating: rating)),
        'POST /bookings/b1/rating': (r) {
          rating = Map<String, Object?>.from(r.data as Map);
          return (201, {'id': 'x', 'stars': 5, 'comment': null, 'revealed': false, 'created_at': '2026-12-01T05:00:00Z'});
        },
      },
    );
    await pumpTrip(tester, api, '/rides/booking/b1/pickup', location: location, sockets: sockets);
    expect(location.listening, isTrue);

    phase = 'in_progress';
    sockets.last.push(rideTrip('in_progress'));
    await tester.pumpAndSettle();
    expect(find.text('Live · on route with Arjun Mehta'), findsOneWidget);
    expect(location.listening, isFalse); // pickup screen gone: sharing stopped
    expect(find.byType(MapPlaceholder), findsOneWidget);

    sockets.last.push({...rideLocation(18.9, 73.1, eta: 3600), 'eta_to': 'drop'});
    await tester.pumpAndSettle();
    expect(find.text('in 1 h'), findsOneWidget);

    phase = 'completed';
    status = 'completed';
    sockets.last.push(rideTrip('completed'));
    await tester.pumpAndSettle();
    expect(find.text('You have arrived in Mumbai'), findsOneWidget);
    await tester.tap(find.text('Rate Arjun Mehta'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('5 stars'));
    await tester.pump();
    await tester.tap(find.text('Submit rating'));
    await tester.pumpAndSettle();
    expect(rating, {'stars': 5, 'comment': null});
    expect(find.text('You rated Arjun Mehta 5 ★'), findsOneWidget);
  });
}
