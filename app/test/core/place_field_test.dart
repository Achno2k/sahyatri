import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/api/token_store.dart';
import 'package:sahyatri/core/places/place.dart';
import 'package:sahyatri/core/widgets/place_field.dart';

import '../support/fake_api.dart';

void main() {
  testWidgets('search, pick a place, field shows it', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final api = FakeApi({
      'GET /places/autocomplete': (r) => (200, {
            'items': [
              {'name': 'Pune', 'description': 'Pune, Maharashtra', 'lat': 18.52, 'lng': 73.85},
            ],
          }),
    });
    Place? picked;
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(ApiClient(baseUrl: 'http://t/v1', tokens: TokenStore(), adapter: api))],
      child: MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, set) => PlaceField(label: 'From', value: picked, onChanged: (p) => set(() => picked = p)),
          ),
        ),
      ),
    ));
    await tester.tap(find.byType(PlaceField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'pu');
    await tester.pump(const Duration(milliseconds: 300)); // debounce fires, request starts
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(api.calls.single.queryParameters, {'q': 'pu'});
    await tester.tap(find.text('Pune, Maharashtra'));
    await tester.pumpAndSettle();
    expect(picked, const Place(name: 'Pune', lat: 18.52, lng: 73.85));
    expect(find.text('Pune'), findsOneWidget);
  });
}
