// Full trip path on ONE device (phase 2a, docs/phase2-trip.md): publish with a pickup point and a route ->
// book with the fee off (no pay step) -> owner heading -> passenger pickup screen ("I'm here") -> start ->
// passenger live trip -> end -> Arrived -> rating. One role runs on the device, the other over REST (rest.dart)
// against the same dev API. Run it twice to see every screen on-device:
//
//   ROLE=owner      device: sign-up, vehicle, 9-step publish wizard, ride is live, My ride, owner trip screen
//                   (Heading to pickup, passenger's position and "I'm here", Start trip, End trip), rate passenger.
//                   REST passenger: books, shares location near the pickup, sends "I'm here", rates.
//   ROLE=passenger  REST owner: publishes (places/nearby, places/route, POST /rides), heading, location
//                   (POST /rides/{id}/location), start, end, rates.
//                   device: search, ride detail, book (no pay step), confirmed booking, Track owner, pickup screen
//                   (car, distance, ETA, I'm here), live trip, Arrived, rating.
//
//   flutter test integration_test/trip_path_test.dart -d <device> --dart-define=ROLE=owner|passenger \
//     [--dart-define=API_BASE_URL=http://10.0.2.2:8081/v1] [--dart-define=STOP_AFTER=booked]
//
// Backend: OTP_DEV_MODE=true PLACES_DEV_MODE=true BOOKING_FEE_ENABLED=false.
// Device setup before the run (the OS location prompt is native, the test can't tap it):
//   Android: adb emu geo fix <lng> <lat> near the origin city; once the app is installed,
//            adb shell pm grant com.sahyatri.sahyatri android.permission.ACCESS_FINE_LOCATION (and
//            ACCESS_COARSE_LOCATION, ACCESS_BACKGROUND_LOCATION, POST_NOTIFICATIONS).
//   iOS sim: xcrun simctl location <sim> set <lat>,<lng>; flutter test installs the app fresh (and removes it after),
//            so run `xcrun simctl privacy <sim> grant location-always com.sahyatri.sahyatri` right after the
//            install, before launch (poll the sim's Containers/Bundle/Application/*/Runner.app/Info.plist).
// Each screenshot logs `[trip] shot trip-<role>-<nn>-<name>` and pauses, so a host watcher can take it.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sahyatri/main.dart' as app;

import 'rest.dart';
import 'support.dart';

const role = String.fromEnvironment('ROLE', defaultValue: 'owner');

/// `booked`: stop once the booking is confirmed (before the trip lifecycle). Default: the whole path.
const stopAfter = String.fromEnvironment('STOP_AFTER');
bool get _stopHere {
  if (stopAfter == 'booked') note('STOP_AFTER=booked: stopping before the trip lifecycle');
  return stopAfter == 'booked';
}

// Fresh users every run: 98 <1 owner run | 2 passenger run> <6-digit stamp> <1 owner | 2 passenger>.
final _stamp = DateTime.now().millisecondsSinceEpoch ~/ 1000 % 1000000;
String _phone(int who) => '98${role == 'owner' ? 1 : 2}${_stamp.toString().padLeft(6, '0')}$who';

/// Letters from the stamp, so names (and search hits) are unique per run.
String _tag() {
  var n = _stamp, s = '';
  for (var i = 0; i < 4; i++, n ~/= 26) {
    s += String.fromCharCode(97 + n % 26);
  }
  return s[0].toUpperCase() + s.substring(1);
}

final ownerName = 'Kabir ${_tag()}';
final passengerName = 'Neha ${_tag()}';

// Different cities per role, so the two runs never meet in search.
final from = role == 'owner' ? 'Pune' : 'Indore';
final to = role == 'owner' ? 'Nashik' : 'Bhopal';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  logTag = 'trip';
  shotPrefix = 'trip-$role-${Platform.isIOS ? 'ios' : 'android'}';
  shotPauseMs = 1500;

  testWidgets('full trip path, $role on device', (t) async {
    assert(role == 'owner' || role == 'passenger', 'pass --dart-define=ROLE=owner|passenger');
    await const FlutterSecureStorage().deleteAll();
    app.main();
    await waitFor(t, find.text('Continue with phone'), timeout: 30);
    note('$role on ${Platform.operatingSystem}: $from -> $to, owner $ownerName, passenger $passengerName');
    role == 'owner' ? await _ownerOnDevice(t) : await _passengerOnDevice(t);
    note('DONE');
  }, timeout: const Timeout(Duration(minutes: 20)));
}

// ================================================================ owner on the device

Future<void> _ownerOnDevice(WidgetTester t) async {
  await signIn(t, _phone(1), newUser: true, shots: false);
  await onboard(t, ownerName, 'Male', shots: false);

  await tab(t, 'Publish');
  await tapIt(t, find.widgetWithText(FilledButton, 'Add vehicle'));
  await type(t, find.byKey(const Key('Make')), 'Maruti');
  await type(t, find.byKey(const Key('Model')), 'Dzire');
  await type(t, find.byKey(const Key('Colour')), 'White');
  await type(t, find.byKey(const Key('Number plate')), 'MH12TP${_stamp % 10000}');
  await hideKeyboard(t);
  await tapIt(t, find.widgetWithText(FilledButton, 'Save'));
  await waitFor(t, find.textContaining('Step 1 of 9'), timeout: 20); // ?then=publish: back to the wizard

  // Publish leaving soon (heading opens 30 min before departure), instant booking.
  await tab(t, 'Publish');
  final pub = await publishRide(t, from: from, to: to, price: 450, instant: true, soon: true, seats: 2, prefix: 'owner-publish');
  note('published: pickup "${pub.pickup}", drop "${pub.drop}", route "${pub.route}", departs ${pub.departAt}');

  // ---- REST passenger: find the ride, book with the fee off (instant -> confirmed, no payment).
  final pax = await RestUser.signUp(_phone(2), passengerName, 'female');
  final config = await pax.config();
  note('GET /config: $config');
  expect(config['booking_fee_enabled'], false, reason: 'run the backend with BOOKING_FEE_ENABLED=false');
  Json? ride;
  for (var i = 0; i < 10 && ride == null; i++) {
    ride = await pax.findRide(from, to, ownerName);
    if (ride == null) await settle(t, 1000);
  }
  if (ride == null) throw TestFailure('passenger search found no ride by $ownerName');
  final rideId = ride['id'] as String;
  final booking = await pax.book(rideId);
  final bookingId = booking['id'] as String;
  note('REST passenger booked $bookingId: status ${booking['status']}, fee ${booking['fee_total_paise']}');
  expect(booking['status'], 'confirmed');
  final pickup = (await pax.booking(bookingId))['pickup'] as Json;
  expect(pickup['name'], pub.pickup, reason: 'confirmed passenger sees the exact pickup the owner chose');

  // ---- Device: My ride shows the passenger, open the trip screen.
  await tapIt(t, find.text('View ride'));
  await waitFor(t, find.textContaining(passengerName), timeout: 20);
  await shot(t, 'owner-my-ride');
  if (_stopHere) return;
  await tapIt(t, find.textContaining('Open trip'));
  await waitFor(t, find.text('CONFIRMED PASSENGERS · 1'), timeout: 20);
  await shot(t, 'owner-trip-ready');

  await tapIt(t, find.widgetWithText(FilledButton, 'Heading to pickup'));
  await waitFor(t, find.text('On the way to pickup'), timeout: 20);
  await shot(t, 'owner-trip-heading');

  // ---- REST passenger at the pickup: shares position, sends "I'm here".
  await pax.shareAt(bookingId, offset(pickup, north: 40));
  final msg = await pax.signal(bookingId, 'here');
  note('signal sent: ${msg['body']}');
  await waitFor(t, find.textContaining('from pickup'), timeout: 30); // passenger_location over /ws
  await shot(t, 'owner-trip-passenger-here');

  // The device's tracker posts the owner's position (POST /rides/{id}/location from the background tracker).
  final seen = await _until(() async => (await pax.live(rideId))['latest_point'] as Json?, seconds: 90, what: 'an owner point from the device tracker (location permission granted?)');
  note('owner tracker point seen by passenger: $seen');

  await tapIt(t, find.widgetWithText(FilledButton, 'Start trip'));
  await tapIt(t, find.text('Start trip').last); // confirm dialog
  await waitFor(t, find.text('Trip in progress'), timeout: 20);
  await shot(t, 'owner-trip-started');
  expect((await pax.live(rideId))['trip_phase'], 'in_progress');

  await tapIt(t, find.widgetWithText(FilledButton, 'End trip'));
  await tapIt(t, find.text('End trip').last);
  await waitFor(t, find.text('Trip ended. Thanks for driving.'), timeout: 20);
  await shot(t, 'owner-trip-ended');
  expect((await pax.booking(bookingId))['status'], 'completed');

  await tapIt(t, find.text('Rate your passengers'));
  await rate(t, passengerName, 'owner-rate-sheet');
  await shot(t, 'owner-rated');
  await pax.rate(bookingId, 5);
  note('REST passenger rated the owner');
}

// ================================================================ passenger on the device

Future<void> _passengerOnDevice(WidgetTester t) async {
  // ---- REST owner: vehicle, publish leaving in 25 min (pickup/drop spots from places/nearby, second route).
  final owner = await RestUser.signUp(_phone(1), ownerName, 'male');
  final vehicle = await owner.addVehicle('MP09TP${_stamp % 10000}');
  final pub = await owner.publish(
    vehicleId: vehicle['id'] as String,
    from: from,
    to: to,
    departAt: DateTime.now().add(const Duration(minutes: 25)),
  );
  final rideId = pub.ride['id'] as String;
  final pickup = pub.pickup, drop = pub.drop;
  note('REST owner published $rideId: pickup "${pickup['name']}", drop "${drop['name']}", fee ${pub.ride['fee_paise']}');

  // ---- Device: sign up, search, ride detail, book.
  await signIn(t, _phone(2), newUser: true, shots: false);
  await onboard(t, passengerName, 'Female', shots: false);
  await waitFor(t, find.text('Find rides'));
  await pickPlace(t, 'LEAVING FROM', from.substring(0, 3), from, field: find.text('LEAVING FROM'));
  await pickPlace(t, 'GOING TO', to.substring(0, 3), to, field: find.text('GOING TO'));
  await shot(t, 'pax-search');
  await tapIt(t, find.widgetWithText(FilledButton, 'Find rides'));
  final card = find.textContaining(ownerName);
  await waitFor(t, card, timeout: 20);
  await shot(t, 'pax-results');
  await t.scrollUntilVisible(card.first, 200, scrollable: find.byType(Scrollable).first);
  await tapIt(t, card);
  await waitFor(t, find.text('Book 1 seat'), timeout: 20);
  expect(find.textContaining('unlocks after your seat is confirmed'), findsWidgets);
  expect(find.text(pickup['name'] as String), findsNothing, reason: 'exact pickup hidden before booking');
  expect(find.textContaining('fee'), findsNothing, reason: 'fee off: no fee lines');
  await shot(t, 'pax-ride-detail');

  await tapIt(t, find.text('Book 1 seat'));
  await waitFor(t, find.text('Your booking'), timeout: 20); // "Message driver" sits below the fold on iOS
  expect(find.textContaining('Pay (test)'), findsNothing, reason: 'fee off: no pay step');
  await waitFor(t, find.text(pickup['name'] as String)); // exact spot unlocked
  await waitFor(t, find.textContaining('once they are on the way'));
  await shot(t, 'pax-booking-confirmed');
  if (_stopHere) return;

  // ---- REST owner heads out: "Track owner" shows (ride_trip over /ws).
  await owner.heading(rideId);
  await _waitOrPull(t, find.text('Track owner'));
  await shot(t, 'pax-booking-heading');
  await tapIt(t, find.text('Track owner'));
  await waitFor(t, find.textContaining('Pickup · ${pickup['name']}'), timeout: 20);

  // Owner 1.5 km south of the pickup: car on the map, distance and ETA (ride_location over /ws).
  await owner.driveAt(rideId, offset(pickup, north: -1500));
  await waitFor(t, find.textContaining('is on the way'), timeout: 30);
  await waitFor(t, find.text('ARRIVES IN'));
  await shot(t, 'pax-pickup');
  await tapIt(t, find.widgetWithText(FilledButton, "I'm here"));
  await waitFor(t, find.textContaining('Sent “I\'m here”'), timeout: 20);
  await shot(t, 'pax-pickup-here');
  final passengers = (await owner.live(rideId))['passengers'] as List;
  note('owner live: ${passengers.length} passenger(s), point ${passengers.isEmpty ? null : (passengers.first as Json)['point']}');

  // ---- REST owner starts: the pickup screen moves to the live trip.
  await settle(t, 6000); // owner location limit: 12 posts a minute
  await owner.driveAt(rideId, pickup);
  await owner.start(rideId);
  await waitFor(t, find.textContaining('Live · on route with'), timeout: 30);
  await owner.driveAt(rideId, between(pickup, drop, 0.3));
  await waitFor(t, find.byWidgetPredicate((w) => w is Text && RegExp(r'^in \d').hasMatch(w.data ?? '')), timeout: 30);
  await shot(t, 'pax-live-trip');

  // ---- REST owner ends: Arrived, then rating.
  await settle(t, 6000);
  await owner.driveAt(rideId, drop);
  await owner.end(rideId);
  await waitFor(t, find.text('Pahunch gaye'), timeout: 30);
  await waitFor(t, find.text('Rate $ownerName'), timeout: 20);
  await shot(t, 'pax-arrived');
  await tapIt(t, find.text('Rate $ownerName'));
  await waitFor(t, find.text('Submit rating'));
  await tapIt(t, find.byTooltip('5 stars'));
  await shot(t, 'pax-rate-sheet');
  await tapIt(t, find.text('Submit rating'));
  await waitFor(t, find.text('You rated $ownerName 5 ★'), timeout: 20);
  await shot(t, 'pax-rated');

  final mine = (await owner.rideBookings(rideId)).firstWhere((b) => b['status'] == 'completed');
  await owner.rate(mine['id'] as String, 5);
  note('REST owner rated the passenger');
}

// ---------------------------------------------------------------- helpers

/// Polls [f] every 2 s until it returns non-null, up to [seconds].
Future<T> _until<T>(Future<T?> Function() f, {int seconds = 30, String what = 'a value'}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (true) {
    final v = await f();
    if (v != null) return v;
    if (DateTime.now().isAfter(end)) throw TestFailure('no $what after $seconds s');
    await Future<void>.delayed(const Duration(seconds: 2));
  }
}

/// Waits 20 s for a live (WebSocket) update, then pulls to refresh as a fallback (logged).
Future<void> _waitOrPull(WidgetTester t, Finder f) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (f.evaluate().isEmpty && DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
  }
  if (f.evaluate().isNotEmpty) return note('live update arrived');
  note('no live update after 20 s, pulling to refresh');
  await t.fling(find.byType(Scrollable).hitTestable().first, const Offset(0, 400), 1000, warnIfMissed: false);
  await waitFor(t, f, timeout: 15);
}
