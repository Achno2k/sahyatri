// Two-device dry run: one role per device, both against the same dev API at the same time.
// The roles meet only through the backend, as two people would.
//
//   flutter test integration_test/duo_test.dart -d <device> --dart-define=ROLE=owner|passenger --dart-define=RUN=<nn>
//     (Android emulator: add --dart-define=API_BASE_URL=http://10.0.2.2:8081/v1)
//
// Both devices need the same RUN. Each step logs `[duo] shot duo-<run>-<platform>-<nn>-<step>`; a host
// watcher tails the log and takes the screenshot during the pause that follows.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sahyatri/main.dart' as app;

import 'support.dart';

const role = String.fromEnvironment('ROLE');

// Fresh users each run: 987660<run 3 digits><1 owner | 2 passenger>.
final _r = int.parse(run);
String phone(int who) => '987660${_r.toString().padLeft(3, '0')}$who';
const _tags = ['Alpha', 'Bravo', 'Cobalt', 'Delta', 'Ember', 'Falcon', 'Garnet', 'Harbor', 'Indigo', 'Jasper'];
final ownerName = 'Kabir ${_tags[_r % 10]}';
final passengerName = 'Neha ${_tags[_r % 10]}';
// Unique route per run, so searches never meet older rides.
const _routes = [
  ('Agra', 'Varanasi'),
  ('Ranchi', 'Patna'),
  ('Mysuru', 'Madurai'),
  ('Kochi', 'Mangaluru'),
  ('Dehradun', 'Rishikesh'),
  ('Amritsar', 'Ludhiana'),
];
final from = _routes[_r % _routes.length].$1;
final to = _routes[_r % _routes.length].$2;

const ownerHello = 'Hi from the owner';
const passengerHello = 'Hi from the passenger';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  logTag = 'duo';
  shotPrefix = 'duo-$run-${Platform.isIOS ? 'ios' : 'android'}';
  shotPauseMs = 1500;

  testWidgets('duo $role', (t) async {
    assert(role == 'owner' || role == 'passenger', 'pass --dart-define=ROLE=owner|passenger');
    await const FlutterSecureStorage().deleteAll();
    app.main();
    await waitFor(t, find.text('Continue with phone'), timeout: 30);
    note('$role on ${Platform.operatingSystem}, run $run, $from -> $to');
    role == 'owner' ? await _owner(t) : await _passenger(t);
    note('DONE');
  }, timeout: const Timeout(Duration(minutes: 25)));
}

Future<void> _owner(WidgetTester t) async {
  await signIn(t, phone(1), newUser: true, shots: false);
  await onboard(t, ownerName, 'Male', shots: false);
  await shot(t, 'signed-up');

  await tab(t, 'Publish');
  await tapIt(t, find.widgetWithText(FilledButton, 'Add vehicle'));
  await type(t, find.byKey(const Key('Make')), 'Maruti');
  await type(t, find.byKey(const Key('Model')), 'Dzire');
  await type(t, find.byKey(const Key('Colour')), 'White');
  await type(t, find.byKey(const Key('Number plate')), 'DL01DU${_r.toString().padLeft(4, '0')}');
  await hideKeyboard(t);
  await tapIt(t, find.widgetWithText(FilledButton, 'Save'));
  await waitFor(t, find.textContaining('Maruti Dzire'));
  await shot(t, 'vehicle-added');

  await tab(t, 'Publish');
  await waitFor(t, find.text('Seats to offer'));
  await pickPlace(t, 'LEAVING FROM', from.substring(0, 3), from);
  await pickPlace(t, 'GOING TO', to.substring(0, 3), to);
  await tapIt(t, find.text('DEPARTURE'));
  await pickTomorrow(t, withTime: true);
  await type(t, find.byKey(const Key('price')), '500');
  await hideKeyboard(t);
  await shot(t, 'publish-filled');
  await t.scrollUntilVisible(find.text('Publish ride'), 200, scrollable: find.byType(Scrollable).first);
  await tapIt(t, find.text('Publish ride'));
  await waitFor(t, find.text('Your ride is live'));
  await shot(t, 'published');

  // Wait for the passenger's request on Your ride, pulling to refresh.
  await tab(t, 'Your rides');
  await tapIt(t, find.text('As driver'));
  await tapIt(t, find.textContaining(from).first);
  await waitFor(t, find.text('Your ride'));
  final asked = DateTime.now();
  await until(t, find.text('Accept'), refresh: () => pull(t), minutes: 12);
  note('request seen after ${secs(asked)} s of waiting');
  await shot(t, 'request-arrived');
  await tapIt(t, find.text('Accept'));
  await waitFor(t, find.text('Mark completed (test)'));
  await shot(t, 'accepted');

  // Chat from the booking (POST /bookings/{id}/conversation), send first, then see the reply live.
  await tapIt(t, find.text('Message ${passengerName.split(' ').first}'));
  await waitFor(t, find.widgetWithText(TextField, 'Message'));
  await send(t, ownerHello);
  await shot(t, 'chat-sent');
  final got = await liveMessage(t, passengerHello);
  note('LIVE passenger message arrived ${got.toStringAsFixed(1)} s after it was sent');
  await shot(t, 'chat-reply-live');

  await back(t);
  await waitFor(t, find.text('Mark completed (test)'));
  await t.scrollUntilVisible(find.text('Mark completed (test)'), 200, scrollable: find.byType(Scrollable).first);
  await tapIt(t, find.text('Mark completed (test)'));
  await waitFor(t, find.text('Rate $passengerName'));
  await shot(t, 'completed');
  await rate(t, passengerName, 'rate-sheet');
  await shot(t, 'rated');
  await seeRatingOnProfile(t);
}

Future<void> _passenger(WidgetTester t) async {
  await signIn(t, phone(2), newUser: true, shots: false);
  await onboard(t, passengerName, 'Female', shots: false);
  await shot(t, 'signed-up');

  // Search until the owner's ride is findable.
  await waitFor(t, find.text('Find rides'));
  await pickPlace(t, 'LEAVING FROM', from.substring(0, 3), from, field: find.text('LEAVING FROM'));
  await pickPlace(t, 'GOING TO', to.substring(0, 3), to, field: find.text('GOING TO'));
  await tapIt(t, find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel ?? '').startsWith('Date, ')));
  await pickTomorrow(t);
  await shot(t, 'search-filled');
  final searching = DateTime.now();
  final ride = find.textContaining(ownerName);
  await until(t, ride, minutes: 12, refresh: () async {
    await tapIt(t, find.widgetWithText(FilledButton, 'Find rides'));
    await settle(t, 1500);
  });
  note('ride found after ${secs(searching)} s of searching');
  await shot(t, 'ride-found');
  await t.scrollUntilVisible(ride.first, 200, scrollable: find.byType(Scrollable).first);
  await tapIt(t, ride);
  await tapIt(t, find.textContaining('Request 1 seat'));
  await waitFor(t, find.textContaining('Pay (test)'), timeout: 20);
  await tapIt(t, find.textContaining('Pay (test)'));
  await waitFor(t, find.text('Message driver'), timeout: 20);
  await shot(t, 'paid');

  // Open the thread and stay in it: the owner's message must arrive live, then reply.
  await tapIt(t, find.text('Message driver'));
  await waitFor(t, find.widgetWithText(TextField, 'Message'));
  await shot(t, 'chat-open');
  final got = await liveMessage(t, ownerHello, minutes: 12);
  note('LIVE owner message arrived ${got.toStringAsFixed(1)} s after it was sent');
  await shot(t, 'chat-owner-live');
  await send(t, passengerHello);
  await shot(t, 'chat-replied');

  // Open the booking from Your rides: wait for the owner to complete the ride, then rate.
  await tab(t, 'Your rides');
  await tapIt(t, find.textContaining(from).first);
  await waitFor(t, find.text('Message driver'));
  await until(t, find.text('Rate $ownerName'), refresh: () => pull(t), minutes: 10);
  await shot(t, 'completed');
  await rate(t, ownerName, 'rate-sheet');
  await shot(t, 'rated');
  await seeRatingOnProfile(t);
}

// ---------------------------------------------------------------- duo helpers

int secs(DateTime since) => DateTime.now().difference(since).inSeconds;

/// Polls for [f], calling [refresh] every 5 s, up to [minutes].
Future<void> until(WidgetTester t, Finder f, {required Future<void> Function() refresh, int minutes = 10}) async {
  final end = DateTime.now().add(Duration(minutes: minutes));
  while (f.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) {
      await shot(t, 'FAIL-until');
      throw TestFailure('gave up after $minutes min waiting for $f');
    }
    await refresh();
    for (var i = 0; i < 50 && f.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  await settle(t, 300);
}

/// Pull to refresh on the page's list.
Future<void> pull(WidgetTester t) async {
  await t.fling(find.byType(Scrollable).hitTestable().first, const Offset(0, 400), 1000, warnIfMissed: false);
  await settle(t, 1500);
}

/// Sends `<text> (t=<epoch ms>)`, so the other device can time the live delivery.
Future<void> send(WidgetTester t, String text) async {
  final body = '$text (t=${DateTime.now().millisecondsSinceEpoch})';
  await type(t, find.byType(TextField).last, body);
  await tapIt(t, find.byTooltip('Send'));
  await waitFor(t, find.text(body));
  await hideKeyboard(t);
}

/// Waits in the open thread (no navigation, no refresh) for a message starting with [prefix];
/// returns seconds between its send stamp and when it showed here.
Future<double> liveMessage(WidgetTester t, String prefix, {int minutes = 5}) async {
  final f = find.textContaining(prefix);
  final end = DateTime.now().add(Duration(minutes: minutes));
  while (f.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) {
      await shot(t, 'FAIL-live');
      throw TestFailure('no live message "$prefix" after $minutes min');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
  final seen = DateTime.now().millisecondsSinceEpoch;
  final text = (t.widget<Text>(f.first).data ?? '');
  final sent = int.parse(RegExp(r't=(\d+)').firstMatch(text)!.group(1)!);
  return (seen - sent) / 1000;
}

/// After both rated, the other's 5 stars show on this user's profile.
Future<void> seeRatingOnProfile(WidgetTester t) async {
  await tab(t, 'Profile');
  await until(t, find.text('5.0 ★ · 1 rating'), refresh: () => pull(t), minutes: 10);
  await shot(t, 'profile-rating');
}
