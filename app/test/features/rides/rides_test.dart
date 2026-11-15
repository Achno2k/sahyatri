import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

final departAt = DateTime.now().toUtc().add(const Duration(days: 2)).toIso8601String();

Map<String, Object?> ride({String status = 'scheduled', int seatsLeft = 3}) => {
      'id': 'r1',
      'driver': {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null, 'rating_avg': null, 'rating_count': 0},
      'vehicle': {'make': 'Hyundai', 'model': 'Venue', 'color': 'White', 'plate': 'MH12AB1234'},
      'origin': {'name': 'Pune', 'lat': 18.52, 'lng': 73.85},
      'destination': {'name': 'Mumbai', 'lat': 19.07, 'lng': 72.87},
      'depart_at': departAt,
      'arrive_at': departAt,
      'seats_total': 3,
      'seats_left': seatsLeft,
      'price_paise': 45000,
      'fee_paise': 1900,
      'currency': 'INR',
      'booking_mode': 'approval',
      'status': status,
      'note': null,
    };

Map<String, Object?> booking(String id,
        {String status = 'pending_approval', bool canRate = false, String rideStatus = 'scheduled', Map<String, dynamic>? myRating}) =>
    {
      'id': id,
      'ride': ride(status: rideStatus),
      'passenger': {'id': 'u2', 'name': 'Meera Rao', 'photo_url': null, 'rating_avg': null, 'rating_count': 0},
      'seats': 1,
      'seat_price_paise': 45000,
      'fee_total_paise': 1900,
      'currency': 'INR',
      'status': status,
      'can_rate': canRate,
      'my_rating': myRating,
      'refund': null,
    };

Future<FakeApi> openRides(WidgetTester tester, Map<String, FakeHandler> routes) async {
  final api = FakeApi({
    'GET /me': (_) => (200, meJson()),
    'GET /me/rides': (r) => (200, {'items': r.queryParameters['tab'] == 'upcoming' ? [ride()] : []}),
    'GET /me/bookings': (r) => (200, {'items': r.queryParameters['tab'] == 'upcoming' ? [booking('b1', status: 'confirmed')] : []}),
    ...routes,
  });
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
  await tester.tap(navLabel('Your rides'));
  await tester.pumpAndSettle();
  return api;
}

Finder inDialog(String text) => find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

void main() {
  testWidgets('lists bookings as passenger and rides as driver', (tester) async {
    await openRides(tester, {
      'GET /me/rides': (r) => (200, {
            'items': switch (r.queryParameters['tab']) {
              'upcoming' => [{...ride(), 'pending_requests': 1, 'confirmed_seats': 0}],
              'cancelled' => [ride(status: 'cancelled')],
              _ => [],
            },
          }),
    });
    expect(find.text('Pune'), findsOneWidget);
    expect(find.text('Confirmed'), findsOneWidget);

    expect(find.text('CANCELLED'), findsNothing);

    await tester.tap(find.text('As driver'));
    await tester.pumpAndSettle();
    expect(find.text('Pune'), findsNWidgets(2));
    expect(find.text('0/3 seats booked · 1 pending'), findsOneWidget);
    expect(find.text('CANCELLED'), findsOneWidget);
  });

  testWidgets('driver accepts one request and declines another', (tester) async {
    final statuses = {'b1': 'pending_approval', 'b2': 'pending_approval'};
    final api = await openRides(tester, {
      'GET /rides/r1': (_) => (200, ride()),
      'GET /rides/r1/bookings': (_) => (200, {'items': [for (final e in statuses.entries) booking(e.key, status: e.value)]}),
      'POST /bookings/b1/accept': (_) {
        statuses['b1'] = 'confirmed';
        return (200, booking('b1', status: 'confirmed'));
      },
      'GET /conversations': (_) => (200, {'items': []}),
      'POST /bookings/b2/decline': (_) {
        statuses['b2'] = 'declined';
        return (200, booking('b2', status: 'declined'));
      },
    });
    await tester.tap(find.text('As driver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pune'));
    await tester.pumpAndSettle();

    expect(find.text('Accept'), findsNWidgets(2));
    await tester.tap(find.text('Accept').first);
    await tester.pumpAndSettle();
    expect(api.count('POST /bookings/b1/accept'), 1);
    expect(find.text('Confirmed'), findsOneWidget);

    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(api.count('POST /bookings/b2/decline'), 1);
    expect(find.text('Declined'), findsOneWidget);
    expect(find.text('Accept'), findsNothing);

    // No POST /bookings/{id}/conversation on this API (404): falls back to the inbox list.
    await tester.tap(find.text('Message Meera'));
    await tester.pumpAndSettle();
    expect(api.count('POST /bookings/b1/conversation'), 1);
    expect(find.textContaining("hasn't messaged yet"), findsOneWidget);
  });

  testWidgets('driver marks the ride completed (test) and rates the passenger', (tester) async {
    var done = false;
    Map<String, dynamic>? rating;
    final api = await openRides(tester, {
      'GET /rides/r1': (_) => (200, ride(status: done ? 'completed' : 'scheduled')),
      'GET /rides/r1/bookings': (_) => (200, {
            'items': [booking('b1', status: done ? 'completed' : 'confirmed', canRate: done && rating == null, myRating: rating)],
          }),
      'POST /dev/rides/r1/complete': (_) {
        done = true;
        return (204, null);
      },
      'POST /bookings/b1/rating': (r) {
        rating = Map<String, dynamic>.from(r.data as Map);
        return (201, {'id': 'x', 'stars': 4, 'comment': null, 'revealed': false, 'created_at': departAt});
      },
    });
    await tester.tap(find.text('As driver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pune'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mark completed (test)'));
    await tester.pumpAndSettle();
    expect(api.count('POST /dev/rides/r1/complete'), 1);
    expect(find.text('Cancel ride'), findsNothing);

    await tester.tap(find.text('Rate Meera Rao'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('4 stars'));
    await tester.pump();
    await tester.enterText(find.widgetWithText(TextField, 'Comment (optional)'), 'On time');
    await tester.tap(find.text('Submit rating'));
    await tester.pumpAndSettle();
    expect(rating, {'stars': 4, 'comment': 'On time'});
    expect(find.text('Rate Meera Rao'), findsNothing);
    expect(find.text('You rated 4 ★'), findsOneWidget);
  });

  testWidgets('driver cancels the ride after confirming', (tester) async {
    final api = await openRides(tester, {
      'GET /rides/r1': (_) => (200, ride()),
      'GET /rides/r1/bookings': (_) => (200, {'items': []}),
      'POST /rides/r1/cancel': (_) => (204, null),
    });
    await tester.tap(find.text('As driver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pune'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Cancel ride'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep ride'));
    await tester.pumpAndSettle();
    expect(api.count('POST /rides/r1/cancel'), 0);

    await tester.tap(find.text('Cancel ride'));
    await tester.pumpAndSettle();
    await tester.tap(inDialog('Cancel ride'));
    await tester.pumpAndSettle();
    expect(api.count('POST /rides/r1/cancel'), 1);
  });

  testWidgets('passenger booking: shows a conflict error, cancels, rates when completed', (tester) async {
    var status = 'confirmed';
    Map<String, dynamic>? rating;
    final api = await openRides(tester, {
      'GET /bookings/b1': (_) => (200, booking('b1', status: status, canRate: status == 'completed' && rating == null, myRating: rating)),
      'POST /bookings/b1/cancel': (_) => (409, envelope('invalid_state', 'This booking can no longer be cancelled.')),
      'POST /bookings/b1/rating': (r) {
        rating = Map<String, dynamic>.from(r.data as Map);
        return (201, {'id': 'x', 'stars': 5, 'comment': null, 'revealed': false, 'created_at': departAt});
      },
    });
    await tester.tap(find.text('Pune'));
    await tester.pumpAndSettle();
    expect(find.text('Message driver'), findsOneWidget);

    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(inDialog('Cancel booking'));
    await tester.pumpAndSettle();
    expect(api.count('POST /bookings/b1/cancel'), 1);
    expect(find.text('This booking can no longer be cancelled.'), findsOneWidget);

    status = 'completed';
    await tester.pump(const Duration(seconds: 5)); // let the error snackbar go
    await tester.fling(find.text('Message driver'), const Offset(0, 400), 1000); // pull to refresh
    await tester.pumpAndSettle();
    expect(find.text('Cancel booking'), findsNothing);
    await tester.tap(find.text('Rate Aditya Patel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('5 stars'));
    await tester.pump();
    await tester.tap(find.text('Submit rating'));
    await tester.pumpAndSettle();
    expect(rating, {'stars': 5, 'comment': null});
    expect(find.text('You rated 5 ★'), findsOneWidget);
  });
}
