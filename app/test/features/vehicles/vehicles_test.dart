import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/token_store.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

Map<String, Object> vehicle(String id, {String color = 'White', int seats = 4}) => {
      'id': id,
      'make': 'Hyundai',
      'model': 'Venue',
      'color': color,
      'plate': 'MH12AB1234',
      'passenger_seats': seats,
      'created_at': '2026-11-01T10:00:00Z',
      'updated_at': '2026-11-01T10:00:00Z',
    };

/// Signed in, on the Profile tab's Vehicles screen.
Future<FakeApi> openVehicles(WidgetTester tester, Map<String, FakeHandler> routes) async {
  final api = FakeApi({'GET /me': (_) => (200, meJson()), ...routes});
  await pumpApp(tester, api, tokens: const Tokens('a1', 'r1'));
  await tester.tap(navLabel('Profile'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, 'Vehicles'));
  await tester.pumpAndSettle();
  return api;
}

Future<void> save(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Save'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
}

Finder field(String label) => find.byKey(Key(label));

void main() {
  testWidgets('empty list shows a hint', (tester) async {
    await openVehicles(tester, {'GET /vehicles': (_) => (200, {'items': []})});
    expect(find.text('No vehicles yet. Add your car to publish rides.'), findsOneWidget);
  });

  testWidgets('add a vehicle, with a server field error first', (tester) async {
    final sent = <Map<String, dynamic>>[];
    final api = await openVehicles(tester, {
      'GET /vehicles': (_) => (200, {'items': []}),
      'POST /vehicles': (r) {
        final body = Map<String, dynamic>.from(r.data as Map);
        sent.add(body);
        if (body['plate'] == 'XXXX') {
          return (422, envelope('validation_error', 'Some fields are invalid.', {'plate': 'not a valid plate'}));
        }
        return (201, {...vehicle('v9', color: body['color'] as String, seats: body['passenger_seats'] as int)});
      },
    });

    await tester.tap(find.text('Add vehicle'));
    await tester.pumpAndSettle();
    await save(tester);
    expect(find.text('Required'), findsNWidgets(4));
    expect(api.count('POST /vehicles'), 0);

    await tester.enterText(field('Make'), 'Hyundai');
    await tester.enterText(field('Model'), 'Venue');
    await tester.enterText(field('Colour'), 'Grey');
    await tester.enterText(field('Number plate'), 'XXXX');
    for (var i = 0; i < 2; i++) {
      await tester.scrollUntilVisible(find.byTooltip('Fewer seats'), 100, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Fewer seats')); // 4 -> 2
    }
    await save(tester);
    expect(find.text('not a valid plate'), findsOneWidget);

    await tester.enterText(field('Number plate'), 'MH 12 AB 1234');
    await save(tester);
    expect(sent.last, {'make': 'Hyundai', 'model': 'Venue', 'color': 'Grey', 'plate': 'MH 12 AB 1234', 'passenger_seats': 2});
    expect(find.text('Hyundai Venue · Grey'), findsOneWidget);
    expect(find.text('MH12AB1234 · 2 passenger seats'), findsOneWidget);
  });

  testWidgets('a field error that arrives after Back is ignored', (tester) async {
    final reply = Completer<(int, Object?)>();
    await openVehicles(tester, {'GET /vehicles': (_) => (200, {'items': []}), 'POST /vehicles': (_) => reply.future});
    await tester.tap(find.text('Add vehicle'));
    await tester.pumpAndSettle();
    for (final f in ['Make', 'Model', 'Colour', 'Number plate']) {
      await tester.enterText(field(f), 'ABCD');
    }
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Saving…'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    reply.complete((422, envelope('validation_error', 'Some fields are invalid.', {'plate': 'not a valid plate'})));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('edit a vehicle', (tester) async {
    Map<String, dynamic>? sent;
    await openVehicles(tester, {
      'GET /vehicles': (_) => (200, {'items': [vehicle('v1')]}),
      'PATCH /vehicles/v1': (r) {
        sent = Map<String, dynamic>.from(r.data as Map);
        return (200, vehicle('v1', color: sent!['color'] as String, seats: sent!['passenger_seats'] as int));
      },
    });

    await tester.tap(find.text('Hyundai Venue · White'));
    await tester.pumpAndSettle();
    expect(find.text('Edit vehicle'), findsOneWidget);
    await tester.enterText(field('Colour'), 'Red');
    for (var i = 0; i < 3; i++) {
      await tester.scrollUntilVisible(find.byTooltip('More seats'), 100, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More seats')); // 4 -> 6, capped
    }
    await save(tester);

    expect(sent?['color'], 'Red');
    expect(sent?['passenger_seats'], 6);
    expect(find.text('Hyundai Venue · Red'), findsOneWidget);
    expect(find.text('MH12AB1234 · 6 passenger seats'), findsOneWidget);
  });

  testWidgets('delete asks first, then removes the vehicle', (tester) async {
    final api = await openVehicles(tester, {
      'GET /vehicles': (_) => (200, {'items': [vehicle('v1'), vehicle('v2', color: 'Blue')]}),
      'DELETE /vehicles/v1': (_) => (204, null),
    });
    final deleteFirst = find.byTooltip('Delete Hyundai Venue').first;

    await tester.tap(deleteFirst);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.count('DELETE /vehicles/v1'), 0);
    expect(find.text('Hyundai Venue · White'), findsOneWidget);

    await tester.tap(deleteFirst);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();
    expect(api.count('DELETE /vehicles/v1'), 1);
    expect(find.text('Hyundai Venue · White'), findsNothing);
    expect(find.text('Hyundai Venue · Blue'), findsOneWidget);
  });
}
