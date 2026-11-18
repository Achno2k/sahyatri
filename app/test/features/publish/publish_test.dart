import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/map/app_map.dart';
import 'package:sahyatri/core/widgets/place_field.dart';
import 'package:sahyatri/features/publish/presentation/publish_screen.dart' show publishNow;

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

const places = {
  'pu': {'name': 'Pune', 'description': 'Pune, Maharashtra', 'lat': 18.52, 'lng': 73.85},
  'mu': {'name': 'Mumbai', 'description': 'Mumbai, Maharashtra', 'lat': 19.07, 'lng': 72.87},
};

Map<String, Object?> spot(String id, String name, double lat, double lng, int d) =>
    {'place_id': id, 'name': name, 'address': '$name Road', 'lat': lat, 'lng': lng, 'distance_m': d, 'kind': 'bus_stand'};

const routeA = 'aaaaaaaa-0000-4000-8000-000000000001';
const routeB = 'aaaaaaaa-0000-4000-8000-000000000002';

Map<String, Object?> rideJson(Map<String, dynamic> body, {int feePaise = 0}) => {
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
      'fee_paise': feePaise,
      'currency': 'INR',
      'booking_mode': body['booking_mode'],
      'status': 'scheduled',
      'trip_phase': 'scheduled',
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
    'GET /places/nearby': (r) => (200, {
          'items': double.parse('${r.queryParameters['lat']}') < 19
              // Out of order on purpose: the app lists nearest first.
              ? [spot('p2', 'HP Petrol Pump Baner', 18.56, 73.79, 2100), spot('p1', 'Shivajinagar Bus Stand', 18.53, 73.85, 400)]
              : [spot('d1', 'Dadar Railway Station', 19.02, 72.84, 900), spot('d2', 'Sion Bus Depot', 19.04, 72.86, 1500)],
        }),
    'POST /places/route': (_) => (200, {
          'items': [
            {'route_id': routeA, 'distance_m': 148000, 'duration_s': 10800, 'summary': 'via Mumbai-Pune Expressway', 'has_tolls': true, 'polyline': '_p~iF~ps|U_ulLnnqC'},
            {'route_id': routeB, 'distance_m': 160000, 'duration_s': 12600, 'summary': 'via NH48', 'has_tolls': null, 'polyline': '_p~iF~ps|U_ulLnnqC'},
          ],
        }),
    'POST /rides': ?post,
  });
  // Tall screen so every step is fully built.
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
  await tester.tap(navLabel('Publish'));
  await tester.pumpAndSettle();
  return api;
}

Future<void> pickPlace(WidgetTester tester, String label, String q, String description) async {
  await tester.tap(find.widgetWithText(PlaceField, label));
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

/// The step's main button: "Continue", "Continue · date" or "Confirm ₹n a seat".
Future<void> next(WidgetTester tester) => tapVisible(
    tester, find.byWidgetPredicate((w) => w is Text && RegExp(r'^(Continue|Confirm ₹)').hasMatch(w.data ?? '')).last);

/// Pickup, drop and route steps with the first spots and the first route.
Future<void> throughRoute(WidgetTester tester) async {
  await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
  await tapVisible(tester, find.text('Shivajinagar Bus Stand'));
  await next(tester);
  await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
  await tapVisible(tester, find.text('Dadar Railway Station'));
  await next(tester);
}

/// Fixes the publish clock at tomorrow [h]:[m]; returns a setter to move it.
void Function(int h, int m) fakeClock(int h, int m) {
  final t = DateTime.now();
  void at(int h, int m) => publishNow = () => DateTime(t.year, t.month, t.day + 1, h, m);
  at(h, m);
  addTearDown(() => publishNow = DateTime.now);
  return at;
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

    expect(find.text('Where will you pick up passengers?'), findsOneWidget);
    expect(find.text('Step 1 of 9 · Pickup'), findsOneWidget);
  });

  testWidgets('pickup: spots near the origin, nearest first, with address and distance; a spot is required', (tester) async {
    final api = await openPublish(tester);
    await next(tester);
    expect(find.text('Choose where you leave from'), findsOneWidget);

    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    final call = api.calls.lastWhere((r) => r.path == '/places/nearby');
    expect(call.queryParameters['lat'], 18.52);
    expect(call.queryParameters['lng'], 73.85);
    final near = find.text('Shivajinagar Bus Stand'), far = find.text('HP Petrol Pump Baner');
    expect(tester.getTopLeft(near).dy, lessThan(tester.getTopLeft(far).dy));
    expect(find.text('Shivajinagar Bus Stand Road · 400 m'), findsOneWidget);
    expect(find.text('HP Petrol Pump Baner Road · 2.1 km'), findsOneWidget);

    await next(tester);
    expect(find.text('Choose a pickup point'), findsOneWidget);
    expect(find.text('Step 1 of 9 · Pickup'), findsOneWidget);
  });

  testWidgets('drop: same city refused; route: alternatives from pickup to drop point, second one chosen', (tester) async {
    Map<String, dynamic>? sent;
    final api = await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });
    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    await tapVisible(tester, find.text('Shivajinagar Bus Stand'));
    await next(tester);
    await pickPlace(tester, 'Going to', 'pu', 'Pune, Maharashtra');
    await next(tester);
    expect(find.text('Pick a different city from where you leave'), findsOneWidget);
    await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
    await next(tester);
    expect(find.text('Choose a drop point'), findsOneWidget);
    await tapVisible(tester, find.text('Dadar Railway Station'));
    await next(tester);

    expect(find.text('Which route will you take?'), findsOneWidget);
    final rq = api.calls.lastWhere((r) => r.path == '/places/route').data as Map;
    expect(rq, {
      'from': {'lat': 18.53, 'lng': 73.85},
      'to': {'lat': 19.02, 'lng': 72.84},
    });
    expect(find.text('3 h · Tolls'), findsOneWidget);
    expect(find.text('148 km · via Mumbai-Pune Expressway'), findsOneWidget);
    expect(find.text('3 h 30 min'), findsOneWidget); // has_tolls null: no toll text
    expect(find.text('160 km · via NH48'), findsOneWidget);
    expect(find.text('Map preview'), findsOneWidget);
    await tapVisible(tester, find.text('160 km · via NH48'));
    final map = tester.widget<AppMap>(find.byType(AppMap));
    expect(map.routes.map((r) => (r.id, r.selected)), [(routeA, false), (routeB, true)]); // chosen line drawn last
    expect(map.markers.map((m) => m.kind), [MapMarkerKind.pickup, MapMarkerKind.drop]);
    for (var i = 0; i < 4; i++) {
      await next(tester); // route, date, time, seats
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester); // booking
    await tapVisible(tester, find.text('Publish ride'));
    expect(sent!['route_id'], routeB);
  });

  testWidgets('checks each step, then publishes pickup, drop, route id, paise and UTC time', (tester) async {
    Map<String, dynamic>? sent;
    final api = await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });

    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    await tapVisible(tester, find.text('Shivajinagar Bus Stand'));
    await tester.enterText(find.descendant(of: find.byKey(const Key('pickup_note')), matching: find.byType(TextField)), 'Near the ATM');
    await next(tester);
    await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
    await tapVisible(tester, find.text('Dadar Railway Station'));
    await next(tester);
    await next(tester); // first route

    expect(find.text('When are you going?'), findsOneWidget);
    await next(tester);
    expect(find.text('What time will you pick up passengers?'), findsOneWidget);
    expect(find.textContaining('Arrives around'), findsOneWidget);
    await next(tester);

    for (var i = 0; i < 4; i++) {
      await tapVisible(tester, find.byTooltip('More seats'));
    }
    expect(find.text('3'), findsOneWidget); // the vehicle has 3 passenger seats
    await tapVisible(tester, find.byTooltip('Fewer seats'));
    await next(tester);

    await next(tester);
    expect(find.text('Enter a price per seat'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('price')), '450');
    await tester.pumpAndSettle();
    expect(find.text('Confirm ₹450 a seat'), findsOneWidget);
    await next(tester);

    await tapVisible(tester, find.text('Instant'));
    await next(tester);

    expect(find.text('Ready to publish your ride?'), findsOneWidget);
    expect(find.text('Pune → Mumbai'), findsOneWidget);
    expect(find.text('Shivajinagar Bus Stand'), findsOneWidget);
    expect(find.text('Near the ATM'), findsOneWidget);
    expect(find.text('Dadar Railway Station'), findsOneWidget);
    expect(find.text('₹450 a seat'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byKey(const Key('note')), matching: find.byType(TextField)), 'One bag each');
    await tapVisible(tester, find.text('Publish ride'));

    expect(api.count('POST /rides'), 1);
    expect(sent!['vehicle_id'], 'v1');
    expect(sent!['origin'], {'name': 'Pune', 'lat': 18.52, 'lng': 73.85});
    expect(sent!['destination'], {'name': 'Mumbai', 'lat': 19.07, 'lng': 72.87});
    expect(sent!['pickup'], {'name': 'Shivajinagar Bus Stand', 'address': 'Shivajinagar Bus Stand Road', 'lat': 18.53, 'lng': 73.85, 'note': 'Near the ATM'});
    expect(sent!['drop'], {'name': 'Dadar Railway Station', 'address': 'Dadar Railway Station Road', 'lat': 19.02, 'lng': 72.84, 'note': null});
    expect(sent!['route_id'], routeA);
    expect(sent!['seats_total'], 2);
    expect(sent!['price_paise'], 45000);
    expect(sent!['booking_mode'], 'instant');
    expect(sent!['note'], 'One bag each');
    expect(sent!.containsKey('stops'), isFalse);
    final at = DateTime.parse(sent!['depart_at'] as String);
    expect(at.isUtc, isTrue);
    expect(at.isAfter(DateTime.now()), isTrue);

    expect(find.text('Your ride is live'), findsOneWidget);
    expect(find.text('Ride published'), findsOneWidget);
    expect(find.textContaining('booking fee'), findsNothing); // fee_paise 0: fee off
    expect(find.text('View ride'), findsOneWidget);

    await tapVisible(tester, find.text('Publish another'));
    expect(find.text('Step 1 of 9 · Pickup'), findsOneWidget);
    expect(find.text('Shivajinagar Bus Stand'), findsNothing);
  });

  testWidgets('live page shows the fee line when the ride carries a fee', (tester) async {
    await openPublish(tester, post: (r) => (201, rideJson(Map<String, dynamic>.from(r.data as Map), feePaise: 1900)));
    await throughRoute(tester);
    for (var i = 0; i < 4; i++) {
      await next(tester); // route, date, time, seats
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    await tapVisible(tester, find.text('Publish ride'));
    expect(find.text('Passengers also pay a ₹19 booking fee per seat in the app.'), findsOneWidget);
  });

  testWidgets('back goes to the previous step and keeps choices', (tester) async {
    await openPublish(tester);
    await throughRoute(tester);
    expect(find.text('Which route will you take?'), findsOneWidget);
    await tapVisible(tester, find.byTooltip('Back'));
    expect(find.text('Where will you drop them?'), findsOneWidget);
    expect(find.text('Mumbai'), findsOneWidget);
  });

  testWidgets('route_id refused by the server sends the owner back to choose a route', (tester) async {
    final api = await openPublish(tester,
        post: (_) => (422, envelope('validation_failed', 'Invalid input', {'route_id': 'Route expired, choose again'})));
    await throughRoute(tester);
    for (var i = 0; i < 4; i++) {
      await next(tester); // route, date, time, seats
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    await tapVisible(tester, find.text('Publish ride'));
    expect(find.text('Which route will you take?'), findsOneWidget);
    expect(find.text('Route expired, choose again'), findsOneWidget);
    expect(api.count('POST /places/route'), 2); // a fresh list with fresh ids
  });

  testWidgets('shows onboarding_required clearly', (tester) async {
    await openPublish(tester, post: (_) => (403, envelope('onboarding_required', 'Onboarding required')));
    await throughRoute(tester);
    for (var i = 0; i < 4; i++) {
      await next(tester);
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    await tapVisible(tester, find.text('Publish ride'));
    expect(find.text('Finish your profile before publishing a ride.'), findsOneWidget);
  });

  testWidgets('approval ride inside 5 h: booking step explains, instant works', (tester) async {
    await openPublish(tester);
    await throughRoute(tester);
    await next(tester); // route
    // Default day is today only when today still has a bookable approval slot; otherwise nothing to check.
    if (!DateUtils.isSameDay(DateTime.now().add(const Duration(hours: 6, minutes: 15)), DateTime.now())) return;
    await next(tester); // date: today
    for (var i = 0; i < 20; i++) {
      await tester.tap(find.byTooltip('Earlier')); // 5 h earlier than the default, still in the future
    }
    await tester.pumpAndSettle();
    await next(tester); // time is in the future
    await next(tester); // seats
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester); // approval by default
    expect(find.text('Requests close 5 hours before departure. Pick a later time, or choose Instant booking.'), findsOneWidget);
    await tapVisible(tester, find.text('Instant'));
    await next(tester);
    expect(find.text('Ready to publish your ride?'), findsOneWidget);
  });
  testWidgets('nested pickup/drop errors from the server show on their step and clear when corrected', (tester) async {
    Map<String, dynamic>? sent;
    var posts = 0;
    await openPublish(tester, post: (r) {
      posts++;
      sent = Map<String, dynamic>.from(r.data as Map);
      if (posts == 1) {
        return (422, envelope('validation_failed', 'Invalid input', {
          'pickup.note': 'Pickup note is too long',
          'pickup.name': 'too long',
          'drop.note': 'Drop note is too long',
        }));
      }
      return (201, rideJson(sent!));
    });
    await pickPlace(tester, 'Leaving from', 'pu', 'Pune, Maharashtra');
    await tapVisible(tester, find.text('Shivajinagar Bus Stand'));
    await tester.enterText(find.descendant(of: find.byKey(const Key('pickup_note')), matching: find.byType(TextField)), 'Long pickup');
    await next(tester);
    await pickPlace(tester, 'Going to', 'mu', 'Mumbai, Maharashtra');
    await tapVisible(tester, find.text('Dadar Railway Station'));
    await tester.enterText(find.descendant(of: find.byKey(const Key('drop_note')), matching: find.byType(TextField)), 'Long drop');
    await next(tester);
    for (var i = 0; i < 4; i++) {
      await next(tester); // route, date, time, seats
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    await tapVisible(tester, find.text('Publish ride'));

    expect(find.text('Step 1 of 9 · Pickup'), findsOneWidget);
    expect(find.text('Pickup note is too long'), findsOneWidget);
    expect(find.text('name: Too long'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byKey(const Key('pickup_note')), matching: find.byType(TextField)), 'Gate 1');
    await tester.pumpAndSettle();
    expect(find.text('Pickup note is too long'), findsNothing);
    await tapVisible(tester, find.text('Shivajinagar Bus Stand'));
    expect(find.text('name: Too long'), findsNothing);
    await next(tester);

    expect(find.text('Drop note is too long'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byKey(const Key('drop_note')), matching: find.byType(TextField)), 'Auto stand');
    await tester.pumpAndSettle();
    expect(find.text('Drop note is too long'), findsNothing);
    for (var i = 0; i < 7; i++) {
      await next(tester); // drop, route, date, time, seats, price, booking
    }
    await tapVisible(tester, find.text('Publish ride'));
    expect(posts, 2);
    expect((sent!['pickup'] as Map)['note'], 'Gate 1');
    expect((sent!['drop'] as Map)['note'], 'Auto stand');
    expect(find.text('Your ride is live'), findsOneWidget);
  });

  testWidgets('an accepted default time stays put while the clock moves on', (tester) async {
    final clock = fakeClock(7, 10); // tomorrow 07:10: earliest approval departure 13:10
    Map<String, dynamic>? sent;
    await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });
    await throughRoute(tester);
    await next(tester); // route
    await next(tester); // date: tomorrow
    expect(find.text('13:15'), findsOneWidget);
    await next(tester); // accepts 13:15
    clock(7, 16); // the default would now be 13:30
    await next(tester); // seats
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    expect(find.textContaining('· 13:15'), findsOneWidget);
    await tapVisible(tester, find.text('Publish ride'));
    final at = DateTime.parse(sent!['depart_at'] as String).toLocal();
    expect((at.hour, at.minute), (13, 15));
  });

  testWidgets('back to the route step keeps the chosen second route', (tester) async {
    Map<String, dynamic>? sent;
    final api = await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });
    await throughRoute(tester);
    await tapVisible(tester, find.text('160 km · via NH48'));
    await next(tester); // route
    expect(find.text('When are you going?'), findsOneWidget);
    await tapVisible(tester, find.byTooltip('Back'));
    expect(find.text('Which route will you take?'), findsOneWidget);
    expect(api.count('POST /places/route'), 2); // fresh ids
    final map = tester.widget<AppMap>(find.byType(AppMap));
    expect(map.routes.map((r) => (r.id, r.selected)), [(routeA, false), (routeB, true)]);
    for (var i = 0; i < 4; i++) {
      await next(tester); // route, date, time, seats
    }
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    await tapVisible(tester, find.text('Publish ride'));
    expect(sent!['route_id'], routeB);
  });

  testWidgets('time picker: 23:59 is kept as chosen', (tester) async {
    fakeClock(7, 10);
    Map<String, dynamic>? sent;
    await openPublish(tester, post: (r) {
      sent = Map<String, dynamic>.from(r.data as Map);
      return (201, rideJson(sent!));
    });
    await throughRoute(tester);
    await next(tester); // route
    await next(tester); // date: tomorrow
    await tapVisible(tester, find.byKey(const Key('time')));
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pumpAndSettle();
    final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
    await tester.enterText(fields.at(0), '11');
    await tester.enterText(fields.at(1), '59');
    await tester.tap(find.text('PM'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('23:59'), findsOneWidget);
    await next(tester); // time
    await next(tester); // seats
    await tester.enterText(find.byKey(const Key('price')), '300');
    await next(tester);
    await next(tester);
    expect(find.textContaining('· 23:59'), findsOneWidget);
    await tapVisible(tester, find.text('Publish ride'));
    final at = DateTime.parse(sent!['depart_at'] as String).toLocal();
    expect((at.hour, at.minute), (23, 59));
  });
}
