import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/widgets/place_field.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

const places = {
  'pu': {'name': 'Pune', 'description': 'Pune, Maharashtra', 'lat': 18.52, 'lng': 73.85},
  'mu': {'name': 'Mumbai', 'description': 'Mumbai, Maharashtra', 'lat': 19.07, 'lng': 72.87},
};

Map<String, Object?> rideJson(Map<String, dynamic> body) => {
      'id': 'r1',
      'driver': {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null, 'rating_avg': null, 'rating_count': 0},
      'vehicle': {'make': 'Hyundai', 'model': 'Venue', 'color': 'White', 'plate': 'MH12AB1234'},
      'origin': body['origin'],
      'destination': body['destination'],
      'depart_at': body['depart_at'],
      'arrive_at': body['depart_at'],
      'seats_total': body['seats_total'],
      'seats_left': body['seats_total'],
      'price_paise': body['price_paise'],
      'fee_paise': 1900,
      'currency': 'INR',
      'booking_mode': body['booking_mode'],
      'status': 'scheduled',
      'note': body['note'],
    };

Future<FakeApi> openPublish(WidgetTester tester, {List<Map<String, Object>>? vehicles, FakeHandler? post}) async {
  final api = FakeApi({
    'GET /me': (_) => (200, meJson()),
    'GET /vehicles': (_) => (200, {
          'items': vehicles ??
              [
                {'id': 'v1', 'make': 'Hyundai', 'model': 'Venue', 'color': 'White', 'plate': 'MH12AB1234', 'passenger_seats': 3},
              ],
        }),
    'GET /places/autocomplete': (r) => (200, {'items': [places[r.queryParameters['q']]]}),
    'POST /rides': ?post,
  });
  // Tall screen so the whole lazy form is built.
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
  await tester.tap(navLabel('Publish'));
  await tester.pumpAndSettle();
  return api;
}

Future<void> pickPlace(WidgetTester tester, String label, String q, String description) async {
  await tester.tap(find.widgetWithText(PlaceField, label.toUpperCase()));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, q);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
  await tester.pumpAndSettle();
  await tester.tap(find.text(description));
  await tester.pumpAndSettle();
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('no vehicle: asks to add one first, then comes back to Publish with it', (tester) async {
    final api = await openPublish(tester, vehicles: []);
    expect(find.text('Add your vehicle first'), findsOneWidget);
    api.routes['POST /vehicles'] = (r) => (201, {
          'id': 'v2',
          ...Map<String, Object?>.from(r.data as Map),
          'created_at': '2026-11-01T10:00:00Z',
          'updated_at': '2026-11-01T10:00:00Z',
        });

    await tester.tap(find.text('Add vehicle'));
    await tester.pumpAndSettle();
    for (final (key, value) in [('Make', 'Maruti'), ('Model', 'Swift'), ('Colour', 'White'), ('Number plate', 'MH12AB1234')]) {
      await tester.enterText(find.byKey(Key(key)), value);
    }
    await tapVisible(tester, find.text('Save'));

    expect(find.text('Publish ride'), findsOneWidget);
    expect(find.text('Maruti Swift · MH12AB1234'), findsOneWidget);
  });

  testWidgets('checks the form, then publishes with paise, UTC time and the chosen options', (tester) async {
    Map<String, dynamic>? sent;
    final api = await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });

    await tapVisible(tester, find.text('Publish ride'));
    expect(find.text('Choose where you leave from'), findsOneWidget);
    expect(find.text('Enter a price per seat'), findsOneWidget);
    expect(api.count('POST /rides'), 0);

    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
    await tester.tap(find.text('DEPARTURE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK')); // date
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK')); // time
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      await tapVisible(tester, find.byTooltip('More seats'));
    }
    expect(find.text('3'), findsOneWidget); // the vehicle has 3 passenger seats
    await tapVisible(tester, find.byTooltip('Fewer seats'));
    await tester.enterText(find.byKey(const Key('price')), '450');
    await tapVisible(tester, find.text('Instant'));
    await tester.enterText(find.byKey(const Key('note')), 'One bag each');
    await tapVisible(tester, find.text('Publish ride'));

    expect(sent, isNotNull);
    expect(sent!['vehicle_id'], 'v1');
    expect(sent!['origin'], {'name': 'Pune', 'lat': 18.52, 'lng': 73.85});
    expect(sent!['destination'], {'name': 'Mumbai', 'lat': 19.07, 'lng': 72.87});
    expect(sent!['seats_total'], 2);
    expect(sent!['price_paise'], 45000);
    expect(sent!['booking_mode'], 'instant');
    expect(sent!['note'], 'One bag each');
    final at = DateTime.parse(sent!['depart_at'] as String);
    expect(at.isUtc, isTrue);
    expect(at.isAfter(DateTime.now()), isTrue);
    expect(find.text('Ride published'), findsOneWidget);
    expect(find.text('View ride'), findsOneWidget);
  });

  testWidgets('shows onboarding_required clearly', (tester) async {
    await openPublish(tester, post: (_) => (403, envelope('onboarding_required', 'Onboarding required')));
    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
    await tester.tap(find.text('DEPARTURE'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('price')), '300');
    await tapVisible(tester, find.text('Publish ride'));
    expect(find.text('Finish your profile before publishing a ride.'), findsOneWidget);
  });
}
