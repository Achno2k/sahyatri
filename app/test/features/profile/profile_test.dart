import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/features/auth/presentation/welcome_screen.dart';
import 'package:sahyatri/features/profile/data/me_repository.dart';
import 'package:sahyatri/features/profile/presentation/profile_screen.dart';
import 'package:sahyatri/main.dart';

import '../../support/app_harness.dart' show meJson, navLabel;
import '../../support/fake_api.dart';

Map<String, Object?> fullMe({num? ratingAvg, int ratingCount = 0, String? bio = 'Drive to Jaipur most months.'}) =>
    {...meJson(), 'bio': bio, 'rating_avg': ratingAvg, 'rating_count': ratingCount};

/// The real app, signed in, opened on the Profile tab. [picker] and [upload] stand in for the gallery and S3.
Future<ProviderContainer> openProfile(
  WidgetTester tester,
  FakeApi api, {
  Future<XFile?> Function()? picker,
  FakeApi? upload,
}) async {
  FlutterSecureStorage.setMockInitialValues({'access_token': 'a1', 'refresh_token': 'r1'});
  final container = ProviderContainer(overrides: [
    apiClientProvider.overrideWith(
      (ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api),
    ),
    if (picker != null) photoPickerProvider.overrideWithValue(picker),
    if (upload != null) uploadDioProvider.overrideWithValue(Dio()..httpClientAdapter = upload),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  await tester.tap(navLabel('Profile'));
  await tester.pumpAndSettle();
  return container;
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows name, phone, bio and "No ratings yet" when rating is null', (tester) async {
    await openProfile(tester, FakeApi({'GET /me': (_) => (200, fullMe())}));
    expect(find.text('Aditya Patel'), findsOneWidget);
    expect(find.text('No ratings yet'), findsOneWidget);
    expect(find.text('+91 98123 45678'), findsOneWidget);
    expect(find.text('Drive to Jaipur most months.'), findsOneWidget);
    expect(find.text('AP'), findsOneWidget);
  });

  testWidgets('a photo that fails to load falls back to initials', (tester) async {
    await openProfile(tester, FakeApi({'GET /me': (_) => (200, {...fullMe(), 'photo_url': 'https://cdn.test/missing.png'})}));
    await tester.pumpAndSettle();
    expect(find.text('AP'), findsOneWidget);
  });

  testWidgets('shows rating average and count', (tester) async {
    await openProfile(tester, FakeApi({'GET /me': (_) => (200, fullMe(ratingAvg: 4.5, ratingCount: 11))}));
    expect(find.text('4.5 ★ · 11 ratings'), findsOneWidget);
    expect(find.text('No ratings yet'), findsNothing);
  });

  testWidgets('edit profile shows a server field error, then saves', (tester) async {
    final sent = <Map<String, dynamic>>[];
    final api = FakeApi({
      'GET /me': (_) => (200, fullMe(bio: null)),
      'PATCH /me': (r) {
        final body = r.data as Map<String, dynamic>;
        sent.add(body);
        if (body['email'] == 'bad@') {
          return (422, envelope('validation_error', 'Some fields are invalid.', {'email': 'must be a valid email'}));
        }
        return (200, {...fullMe(), 'bio': body['bio'], 'email': body['email']});
      },
    });
    await openProfile(tester, api);
    await tapVisible(tester, find.text('Edit profile'));

    await tester.enterText(find.widgetWithText(TextField, 'Email (optional)'), 'bad@');
    await tester.enterText(find.widgetWithText(TextField, 'Bio (optional)'), 'Happy to stop for chai.');
    await tapVisible(tester, find.text('Save'));
    expect(find.text('must be a valid email'), findsOneWidget);
    expect(sent.single.keys.toSet(), {'name', 'gender', 'email', 'dob', 'bio'});
    expect(sent.single['dob'], isNull);

    await tester.enterText(find.widgetWithText(TextField, 'Email (optional)'), 'adi@example.com');
    await tapVisible(tester, find.text('Save'));
    expect(sent.last['email'], 'adi@example.com');
    expect(find.text('Edit profile'), findsOneWidget); // back on the profile list row
    expect(find.text('Happy to stop for chai.'), findsOneWidget);
  });

  testWidgets('a field error that arrives after Back is ignored', (tester) async {
    final reply = Completer<(int, Object?)>();
    await openProfile(tester, FakeApi({'GET /me': (_) => (200, fullMe()), 'PATCH /me': (_) => reply.future}));
    await tapVisible(tester, find.text('Edit profile'));
    await tester.enterText(find.widgetWithText(TextField, 'Email (optional)'), 'bad@');
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Saving…'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    reply.complete((422, envelope('validation_error', 'Some fields are invalid.', {'email': 'must be a valid email'})));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Edit profile'), findsOneWidget); // still on the profile
  });

  testWidgets('log out asks first, then signs out to welcome', (tester) async {
    final api = FakeApi({'GET /me': (_) => (200, fullMe()), 'POST /auth/logout': (_) => (204, null)});
    await openProfile(tester, api);

    await tapVisible(tester, find.widgetWithText(OutlinedButton, 'Log out'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.count('POST /auth/logout'), 0);

    await tapVisible(tester, find.widgetWithText(OutlinedButton, 'Log out'));
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Log out')));
    await tester.pumpAndSettle();
    expect(api.count('POST /auth/logout'), 1);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });

  group('photo', () {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);

    testWidgets('uploads to the presigned URL with exactly its headers, then reloads /me', (tester) async {
      final api = FakeApi({
        'GET /me': (_) => (200, fullMe()),
        'POST /me/photo-url': (r) => (200, {
              'upload_url': 'https://s3.test/users/u1/p.png',
              'method': 'PUT',
              'headers': {'Content-Type': 'image/png', 'Content-Length': '${png.length}'},
              'photo_url': 'https://cdn.test/users/u1/p.png',
              'expires_at': '2026-11-14T10:00:00Z',
            }),
      });
      final s3 = FakeApi({'PUT https://s3.test/users/u1/p.png': (_) => (200, null)});
      await openProfile(tester, api, picker: () async => XFile.fromData(png, name: 'p.png'), upload: s3);
      final meReads = api.count('GET /me');

      await tester.tap(find.byType(ProfileAvatar));
      await tester.pumpAndSettle();

      expect(api.calls.firstWhere((c) => c.path == '/me/photo-url').data, {'content_type': 'image/png', 'size_bytes': 12});
      final put = s3.calls.single;
      expect(put.data, png);
      expect(put.headers['Content-Type'], 'image/png');
      expect(put.headers.containsKey('Authorization'), isFalse);
      expect(api.count('GET /me'), meReads + 1);
    });

    testWidgets('rejects GIFs and files over 5 MB before asking for a URL', (tester) async {
      var pick = XFile.fromData(Uint8List.fromList('GIF89a......'.codeUnits), name: 'a.gif');
      final api = FakeApi({'GET /me': (_) => (200, fullMe())});
      await openProfile(tester, api, picker: () async => pick);

      await tester.tap(find.byType(ProfileAvatar));
      await tester.pumpAndSettle();
      expect(find.text('Use a JPEG, PNG or WebP photo'), findsOneWidget);

      pick = XFile.fromData(Uint8List(maxPhotoBytes + 1)..setAll(0, png), name: 'big.png');
      await tester.tap(find.byType(ProfileAvatar));
      await tester.pumpAndSettle();
      expect(find.text('Photo must be 5 MB or smaller'), findsOneWidget);
      expect(api.count('POST /me/photo-url'), 0);
    });
  });

  test('imageContentType reads magic bytes', () {
    expect(imageContentType(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
    expect(imageContentType(Uint8List.fromList('RIFF\x00\x00\x00\x00WEBPVP8 '.codeUnits)), 'image/webp');
    expect(imageContentType(Uint8List.fromList('RIFF\x00\x00\x00\x00WAVEfmt '.codeUnits)), isNull);
    expect(imageContentType(Uint8List(0)), isNull);
  });
}
