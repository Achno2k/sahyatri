import 'dart:async';
import 'package:sahyatri/core/widgets/place_field.dart';

import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/format.dart' show rideDate;
import 'package:sahyatri/core/router.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

Map<String, Object?> place(String name, double lat, double lng) => {'name': name, 'lat': lat, 'lng': lng};

Map<String, Object?> summary({String mode = 'instant', int seatsLeft = 3}) => {
      'id': 'r1',
      'driver': {'id': 'd1', 'name': 'Arjun Mehta', 'photo_url': null, 'rating_avg': 4.8, 'rating_count': 12},
      'vehicle': {'make': 'Maruti', 'model': 'Ciaz', 'color': 'White', 'plate': null},
      'origin': place('Delhi', 28.61, 77.21),
      'destination': place('Jaipur', 26.91, 75.79),
      'depart_at': '2026-12-01T01:00:00Z',
      'arrive_at': '2026-12-01T06:10:00Z',
      'seats_total': 3,
      'seats_left': seatsLeft,
      'price_paise': 69000,
      'fee_paise': 1900,
      'currency': 'INR',
      'booking_mode': mode,
      'status': 'scheduled',
    };

Map<String, Object?> ride({String mode = 'instant', bool isDriver = false, int seatsLeft = 3}) => {
      ...summary(mode: mode, seatsLeft: seatsLeft),
      'distance_m': 270000,
      'duration_s': 18600,
      'route_polyline': '',
      'note': 'AC car, one bag each',
      'stops': [],
      'is_driver': isDriver,
      'has_live_bookings': false,
      'my_booking': null,
      'cancelled_at': null,
      'completed_at': null,
      'created_at': '2026-11-10T10:00:00Z',
    };

Map<String, Object?> booking(String status, {String mode = 'instant', int seats = 1}) => {
      'id': 'b1',
      'ride': summary(mode: mode),
      'passenger': {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null, 'rating_avg': null, 'rating_count': 0},
      'seats': seats,
      'seat_price_paise': 69000,
      'fee_total_paise': 1900 * seats,
      'currency': 'INR',
      'status': status,
      'hold_expires_at': '2026-11-14T10:10:00Z',
      'approval_expires_at': mode == 'approval' ? '2026-11-14T22:00:00Z' : null,
      'cancelled_by': null,
      'cancel_reason': null,
      'paid_at': null,
      'confirmed_at': null,
      'closed_at': null,
      'created_at': '2026-11-14T10:00:00Z',
      'payment': {
        'order_id': 'o1',
        'gateway_order_id': 'dev_order_1',
        'amount_paise': 1900 * seats,
        'currency': 'INR',
        'status': 'created',
        'key_id': null,
        'dev_mode': true,
      },
      'refund': null,
      'can_rate': false,
    };

Map<String, dynamic> body(FakeApi api, String key) =>
    api.calls.lastWhere((r) => '${r.method} ${r.path}' == key).data as Map<String, dynamic>;

FakeApi bookingApi({String mode = 'instant', bool isDriver = false, Map<String, FakeHandler> extra = const {}}) {
  var status = 'awaiting_payment';
  return FakeApi({
    'GET /me': (_) => (200, meJson()),
    'GET /config': (_) => (200, {'booking_fee_enabled': true}), // fee-on flow
    'GET /rides/r1': (_) => (200, ride(mode: mode, isDriver: isDriver)),
    'POST /rides/r1/bookings': (_) => (201, booking('awaiting_payment', mode: mode)),
    'GET /bookings/b1': (_) => (200, booking(status, mode: mode)),
    'POST /bookings/b1/payment/verify': (_) {
      status = mode == 'instant' ? 'confirmed' : 'pending_approval';
      return (200, booking(status, mode: mode));
    },
    ...extra,
  });
}

Future<void> openRide(WidgetTester tester, FakeApi api) async {
  final c = await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
  c.read(routerProvider).push('/search/ride/r1');
  await tester.pumpAndSettle();
}

Future<void> pickPlace(WidgetTester tester, String field, String query, String name) async {
  await tester.tap(find.widgetWithText(PlaceField, field.toUpperCase()));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, query);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, name));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('search sends places, India date and seats, then opens a result', (tester) async {
    final api = bookingApi(extra: {
      'GET /places/autocomplete': (r) => (200, {
            'items': [
              r.queryParameters['q'] == 'del' ? place('Delhi', 28.61, 77.21) : place('Jaipur', 26.91, 75.79),
            ],
          }),
      'GET /search/rides': (_) => (200, {'items': [summary()], 'next_cursor': null}),
    });
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));

    await pickPlace(tester, 'Leaving from', 'del', 'Delhi');
    await pickPlace(tester, 'Going to', 'jai', 'Jaipur');
    await tester.tap(find.byTooltip('More seats'));
    await tester.tap(find.widgetWithText(FilledButton, 'Find rides'));
    await tester.pumpAndSettle();

    final q = api.calls.lastWhere((r) => r.path == '/search/rides').queryParameters;
    expect(q, {
      'from_lat': 28.61,
      'from_lng': 77.21,
      'to_lat': 26.91,
      'to_lng': 75.79,
      'date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
      'seats': 2,
    });
    expect(find.textContaining('Arjun Mehta · 4.8 ★'), findsOneWidget);
    expect(find.text('₹690'), findsOneWidget);
    expect(find.text('Instant booking'), findsOneWidget);

    await tester.ensureVisible(find.textContaining('Arjun Mehta'));
    await tester.tap(find.textContaining('Arjun Mehta'));
    await tester.pumpAndSettle();
    expect(find.text('Book 2 seats'), findsOneWidget);
  });

  testWidgets('iOS picks the date on a wheel sheet (IOS-07)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpApp(tester, bookingApi(), tokens: const Tokens('a1', 'r1'));

    await tester.tap(find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel ?? '').startsWith('Date, ')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
    final tomorrow = DateUtils.dateOnly(DateTime.now()).add(const Duration(days: 1));
    tester.widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker)).onDateTimeChanged(tomorrow);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text(rideDate(tomorrow)), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('search without places asks for them and sends nothing', (tester) async {
    final api = bookingApi();
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    await tester.tap(find.widgetWithText(FilledButton, 'Find rides'));
    await tester.pump();

    expect(find.text('Choose where you are leaving from and going to'), findsOneWidget);
    expect(api.count('GET /search/rides'), 0);
  });

  testWidgets('instant ride: book with Idempotency-Key, Pay (test), seat booked', (tester) async {
    final api = bookingApi();
    await openRide(tester, api);

    expect(find.text('+ ₹19 fee now'), findsOneWidget);
    await tester.tap(find.text('Book 1 seat'));
    await tester.pumpAndSettle();

    final post = api.calls.lastWhere((r) => r.path == '/rides/r1/bookings');
    expect(post.data, {'seats': 1});
    expect((post.headers['Idempotency-Key'] as String).length, greaterThanOrEqualTo(8));

    await tester.tap(find.text('Pay (test) ₹19'));
    await tester.pumpAndSettle();

    expect(body(api, 'POST /bookings/b1/payment/verify'), {
      'razorpay_order_id': 'dev_order_1',
      'razorpay_payment_id': 'dev_pay',
      'razorpay_signature': 'dev',
    });
    expect(find.text('Seat booked'), findsOneWidget);
    expect(find.text('View booking'), findsOneWidget);
    expect(find.text('Message driver'), findsOneWidget);
  });

  testWidgets('approval ride: request, pay, request sent', (tester) async {
    final api = bookingApi(mode: 'approval');
    await openRide(tester, api);

    await tester.scrollUntilVisible(find.text('Driver approves requests'), 200);
    expect(find.text('Driver approves requests'), findsOneWidget);
    await tester.tap(find.text('Request 1 seat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay (test) ₹19'));
    await tester.pumpAndSettle();

    expect(find.text('Request sent'), findsOneWidget);
    expect(find.text('View booking'), findsOneWidget);
  });

  testWidgets('booking refusals show clear messages; a new key follows a refused request', (tester) async {
    var code = 'own_ride';
    final api = bookingApi(extra: {
      'POST /rides/r1/bookings': (_) => (code == 'onboarding_required' ? 403 : 409, envelope(code, 'x')),
    });
    await openRide(tester, api);

    final messages = {
      'own_ride': "This is your own ride, so you can't book it.",
      'onboarding_required': 'Finish your profile before booking a seat.',
      'seats_unavailable': 'Not enough seats left on this ride. Try fewer seats.',
      'too_many_holds': 'You already have 2 unpaid bookings. Pay for one or let it expire first.',
    };
    for (final entry in messages.entries) {
      code = entry.key;
      await tester.tap(find.text('Book 1 seat'));
      await tester.pumpAndSettle();
      expect(find.text(entry.value), findsOneWidget);
    }
    final keys = api.calls.where((r) => r.path == '/rides/r1/bookings').map((r) => r.headers['Idempotency-Key']);
    expect(keys.toSet().length, 4);
  });

  testWidgets('hold expired at payment shows the expired booking', (tester) async {
    var expired = false;
    final api = bookingApi(extra: {
      'GET /bookings/b1': (_) => (200, booking(expired ? 'expired' : 'awaiting_payment')),
      'POST /bookings/b1/payment/verify': (_) {
        expired = true;
        return (409, envelope('deadline_passed', 'x'));
      },
    });
    await openRide(tester, api);
    await tester.tap(find.text('Book 1 seat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pay (test) ₹19'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Your seat hold expired'), findsOneWidget);
    expect(find.textContaining('Pay (test)'), findsNothing);
  });

  testWidgets('driver sees their own ride without a book button', (tester) async {
    final api = bookingApi(isDriver: true);
    await openRide(tester, api);

    expect(find.textContaining('This is your ride'), findsOneWidget);
    expect(find.text('Book 1 seat'), findsNothing);
  });

  testWidgets("server's booking_open wins over the local cutoff", (tester) async {
    final api = bookingApi(mode: 'approval', extra: {
      'GET /rides/r1': (_) => (200, {...ride(mode: 'approval'), 'booking_open': false, 'bookable_until': '2026-01-01T00:00:00Z'}),
    });
    await openRide(tester, api);

    expect(find.textContaining('Requests close 5 hours before departure'), findsOneWidget);
    expect(find.text('Request 1 seat'), findsNothing);
  });
  testWidgets('editing a filter drops old results, their cursor and late responses', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final pages = <Completer<(int, Object?)>>[];
    final api = bookingApi(extra: {
      'GET /places/autocomplete': (r) => (200, {
            'items': [r.queryParameters['q'] == 'del' ? place('Delhi', 28.61, 77.21) : place('Jaipur', 26.91, 75.79)],
          }),
      'GET /search/rides': (_) {
        pages.add(Completer());
        return pages.last.future;
      },
    });
    await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    await pickPlace(tester, 'Leaving from', 'del', 'Delhi');
    await pickPlace(tester, 'Going to', 'jai', 'Jaipur');

    Future<void> sent(int n) async {
      for (var i = 0; i < 50 && pages.length < n; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(pages, hasLength(n));
    }

    await tester.tap(find.widgetWithText(FilledButton, 'Find rides'));
    await sent(1);
    pages.last.complete((200, {'items': [summary()], 'next_cursor': 'c1'}));
    await tester.pumpAndSettle();
    expect(find.text('Show more rides'), findsOneWidget);

    await tester.tap(find.byTooltip('More seats')); // filter edit
    await tester.pump();
    expect(find.textContaining('Arjun Mehta'), findsNothing);
    expect(find.text('Show more rides'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Find rides'));
    await sent(2);
    final q = api.calls.last.queryParameters;
    expect(q['seats'], 2);
    expect(q.containsKey('cursor'), isFalse);

    await tester.tap(find.byTooltip('Fewer seats')); // edit while the search is in flight
    await tester.pump();
    pages.last.complete((200, {'items': [summary()], 'next_cursor': null}));
    await tester.pumpAndSettle();
    expect(find.textContaining('Arjun Mehta'), findsNothing, reason: 'response for the old filters is ignored');
  });
  testWidgets('seat cap follows the reloaded ride after coming back from payment', (tester) async {
    var left = 3;
    final api = bookingApi(extra: {
      'GET /rides/r1': (_) => (200, ride(seatsLeft: left)),
      'POST /rides/r1/bookings': (_) {
        left = 1; // someone else took seats meanwhile
        return (201, booking('awaiting_payment', seats: 3));
      },
    });
    final c = await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
    c.read(routerProvider).push('/search/ride/r1?seats=3');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Book 3 seats'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(api.count('GET /rides/r1'), 2);
    expect(find.text('Book 1 seat'), findsOneWidget);
    expect(find.widgetWithIcon(IconButton, Icons.add), findsNothing, reason: 'one seat left: no stepper');
  });
}
