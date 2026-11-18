// Helpers shared by the integration tests (demo_path_test, duo_test).
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/widgets/fields.dart' show BottomActionBar;
import 'package:sahyatri/features/publish/presentation/publish_widgets.dart' show ChoiceTile;

const run = String.fromEnvironment('RUN', defaultValue: '01');
const shotDir = String.fromEnvironment('SHOT_DIR');

final tomorrow = DateTime.now().add(const Duration(days: 1)).day;

/// Log tag and screenshot name prefix. duo_test sets both and a pause, so a host watcher reading the
/// log can take the screenshot (works on the emulator too, where SHOT_DIR on the host is unreachable).
String logTag = 'ios-qa';
String shotPrefix = 'ios';
int shotPauseMs = 0;

int _n = 0;

void note(String m) => debugPrint('[$logTag] $m');

Future<void> settle(WidgetTester t, [int ms = 600]) async {
  // Spinners never settle; pump real time instead of pumpAndSettle.
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// Tomorrow on the platform's picker: the wheel sheet on iOS (IOS-07), Material date (and time) dialogs elsewhere.
Future<void> pickTomorrow(WidgetTester t, {bool withTime = false}) async {
  await waitFor(t, find.byWidgetPredicate((w) => w is CupertinoDatePicker || w is DatePickerDialog));
  await shot(t, 'date-picker');
  final wheel = find.byType(CupertinoDatePicker);
  if (wheel.evaluate().isNotEmpty) {
    final d = DateTime.now().add(const Duration(days: 1));
    t.widget<CupertinoDatePicker>(wheel).onDateTimeChanged(DateTime(d.year, d.month, d.day, 10));
    await tapIt(t, find.text('Done'));
    return;
  }
  await tapIt(t, find.descendant(of: find.byType(DatePickerDialog), matching: find.text('$tomorrow')));
  await tapIt(t, find.text('OK'));
  if (!withTime) return;
  await waitFor(t, find.text('OK'));
  await shot(t, 'time-picker');
  await tapIt(t, find.text('OK'));
}

Future<void> waitFor(WidgetTester t, Finder f, {int timeout = 15}) async {
  final end = DateTime.now().add(Duration(seconds: timeout));
  while (f.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) {
      await shot(t, 'FAIL-waiting');
      throw TestFailure('timed out waiting for $f');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
  await settle(t, 300);
}

Future<void> shot(WidgetTester t, String name) async {
  await settle(t, 700);
  _n++;
  final full = '$shotPrefix-${_n.toString().padLeft(2, '0')}-$name';
  note('shot $full');
  if (shotPauseMs > 0) await settle(t, shotPauseMs);
  if (shotDir.isEmpty) return;
  final req = File('$shotDir/req')..writeAsStringSync(full);
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (req.existsSync() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<void> tapIt(WidgetTester t, Finder f) async {
  await waitFor(t, f);
  await t.ensureVisible(f.first);
  await settle(t, 300);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t);
}

/// Taps the field (real keyboard comes up), types, optionally shoots with the keyboard open.
Future<void> type(WidgetTester t, Finder f, String text, {String? keyboardShot}) async {
  await tapIt(t, f);
  // Type into the field the tap focused: the keyed finder can come up empty while the keyboard
  // relayouts the step (seen on the review step's note field).
  final focused = find.byWidgetPredicate((w) => w is EditableText && w.focusNode.hasFocus);
  await waitFor(t, focused);
  await t.enterText(focused.first, text);
  await settle(t);
  if (keyboardShot != null) await shot(t, keyboardShot);
}

Future<void> hideKeyboard(WidgetTester t) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await SystemChannels.textInput.invokeMethod('TextInput.hide');
  await settle(t, 800);
}

Future<void> back(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await settle(t);
}

/// Pops pushed pages until the tab bar shows, then taps the tab.
Future<void> tab(WidgetTester t, String label) async {
  await hideKeyboard(t);
  for (var i = 0; i < 6 && find.byType(NavigationBar).hitTestable().evaluate().isEmpty; i++) {
    await back(t);
  }
  final dest = find.descendant(of: find.byType(NavigationBar), matching: find.text(label));
  await tapIt(t, dest);
  // A second tap on the current tab pops that branch back to its root.
  await tapIt(t, dest);
  await settle(t, 800);
}

Future<void> pickPlace(WidgetTester t, String label, String q, String city, {Finder? field, String? sheetShot}) async {
  await tapIt(t, field ?? find.text(label));
  final input = find.descendant(of: find.byType(BottomSheet), matching: find.byType(TextField));
  await waitFor(t, input);
  await t.enterText(input, q);
  final hit = find.descendant(of: find.byType(ListTile), matching: find.text(city));
  await waitFor(t, hit);
  if (sheetShot != null) await shot(t, sheetShot);
  await tapIt(t, hit);
  await settle(t, 800);
}

// ---------------------------------------------------------------- publish wizard (9 steps)

/// The wizard's main button (Continue / Confirm ₹… a seat / Publish ride).
final _primary = find.descendant(of: find.byType(BottomActionBar), matching: find.byType(FilledButton));

Future<void> _step(WidgetTester t, int n) => waitFor(t, find.textContaining('Step $n of 9'), timeout: 20);

Future<void> _continue(WidgetTester t, int next) async {
  await hideKeyboard(t);
  await tapIt(t, _primary);
  await _step(t, next);
}

/// Picks the nearest meeting spot (GET /places/nearby, nearest first) and returns its name.
Future<String> _spot(WidgetTester t, String noteKey, String note, String shotName) async {
  final spots = find.byType(ChoiceTile);
  await waitFor(t, spots, timeout: 20);
  final name = t.widget<ChoiceTile>(spots.first).title;
  await tapIt(t, spots.first);
  // The note field sits under the spot list (up to 20, built lazily).
  final field = find.byKey(Key(noteKey));
  await t.scrollUntilVisible(field, 300, scrollable: find.byType(Scrollable).first);
  await type(t, field, note);
  await hideKeyboard(t);
  await shot(t, shotName);
  return name;
}

/// Sets the time step to [target] minutes after midnight with the -/+ (quarter hour) buttons.
Future<void> _setTime(WidgetTester t, int target) async {
  int shown() {
    final s = t.widget<Text>(find.descendant(of: find.byKey(const Key('time')), matching: find.byType(Text))).data!;
    return int.parse(s.substring(0, 2)) * 60 + int.parse(s.substring(3, 5));
  }

  for (var i = 0; i < 100 && shown() != target; i++) {
    await t.tap(find.byTooltip(shown() > target ? 'Earlier' : 'Later'));
    await t.pump(const Duration(milliseconds: 60));
  }
  await settle(t);
  if (shown() != target) throw TestFailure('time step shows ${shown()} min, wanted $target');
}

/// Taps [day] in the date step's calendar (goes to the next month when it is not shown).
Future<void> _pickDay(WidgetTester t, DateTime day) async {
  final cell = find.descendant(of: find.byType(CalendarDatePicker), matching: find.text('${day.day}'));
  if (cell.evaluate().isEmpty) await tapIt(t, find.byTooltip('Next month'));
  await tapIt(t, cell);
}

/// What [publishRide] published, as the wizard showed it.
typedef Published = ({String pickup, String drop, String route, DateTime departAt});

/// Drives the 9-step publish wizard on the Publish tab: origin and its nearest pickup spot, destination and
/// its nearest drop spot, the second route on the map, date, time, seats, price, booking mode, review, publish.
/// [soon]: today, the first quarter hour 12+ min from now (owner can head out right away; instant only).
/// Otherwise tomorrow 17:00.
Future<Published> publishRide(
  WidgetTester t, {
  required String from,
  required String to,
  required int price,
  bool instant = false,
  bool soon = false,
  int seats = 1,
  String prefix = 'publish',
}) async {
  assert(!soon || instant, 'approval requests close 5 h before departure');
  await _step(t, 1);
  await shot(t, '$prefix-1-pickup-empty');
  await pickPlace(t, 'Leaving from', from.substring(0, 3), from, sheetShot: '$prefix-place-sheet');
  final pickup = await _spot(t, 'pickup_note', 'Near the ATM, gate 1', '$prefix-1-pickup-spot');
  await _continue(t, 2);

  await pickPlace(t, 'Going to', to.substring(0, 3), to);
  final drop = await _spot(t, 'drop_note', 'By the auto stand', '$prefix-2-drop-spot');
  await _continue(t, 3);

  // Route choice (POST /places/route): up to 3 options on the map; take the second.
  final routes = find.byType(ChoiceTile);
  await waitFor(t, routes, timeout: 20);
  final pick = routes.evaluate().length > 1 ? routes.at(1) : routes.first;
  final route = t.widget<ChoiceTile>(pick).subtitle ?? '';
  await tapIt(t, pick);
  note('route picked: $route (${routes.evaluate().length} options)');
  await shot(t, '$prefix-3-route');
  await _continue(t, 4);

  final now = DateTime.now();
  final day = soon ? DateUtils.dateOnly(now) : DateUtils.dateOnly(now.add(const Duration(days: 1)));
  await _pickDay(t, day);
  await shot(t, '$prefix-4-date');
  await _continue(t, 5);

  final nowMins = now.hour * 60 + now.minute;
  final mins = soon ? (nowMins + 12 + 14) ~/ 15 * 15 : 17 * 60;
  if (soon && mins > 23 * 60 + 45) throw TestFailure('too close to midnight for a ride leaving soon; run after 00:00');
  await _setTime(t, mins);
  await shot(t, '$prefix-5-time');
  await _continue(t, 6);

  for (var i = 1; i < seats; i++) {
    await tapIt(t, find.byTooltip('More seats'));
  }
  await shot(t, '$prefix-6-seats');
  await _continue(t, 7);

  await type(t, find.byKey(const Key('price')), '$price', keyboardShot: '$prefix-7-price-keyboard');
  await _continue(t, 8);

  await tapIt(t, find.text(instant ? 'Instant' : 'Review every request'));
  await shot(t, '$prefix-8-booking');
  await _continue(t, 9);

  await waitFor(t, find.text('Ready to publish your ride?'));
  await settle(t, 1000); // let the step slide in, or the tap lands on a review row
  await type(t, find.byKey(const Key('note')), 'AC car, small boot');
  await hideKeyboard(t);
  await shot(t, '$prefix-9-review');
  await tapIt(t, find.widgetWithText(FilledButton, 'Publish ride'));
  await waitFor(t, find.text('Your ride is live'), timeout: 20);
  await shot(t, '$prefix-live');
  return (pickup: pickup, drop: drop, route: route, departAt: day.add(Duration(minutes: mins)));
}

/// After "Request/Book": fee on → the pay step (test checkout), then the booking; fee off → the booking.
Future<void> payIfAsked(WidgetTester t) async {
  final pay = find.textContaining('Pay (test)'), booking = find.text('Message driver');
  await waitFor(t, find.byWidgetPredicate((w) => w is Text && ((w.data ?? '').startsWith('Pay (test)') || w.data == 'Message driver')),
      timeout: 20);
  if (pay.evaluate().isNotEmpty) {
    await shot(t, 'pay');
    await tapIt(t, pay);
  }
  await waitFor(t, booking, timeout: 20);
}

Future<void> signIn(WidgetTester t, String phone, {required bool newUser, bool shots = true}) async {
  await tapIt(t, find.text('Continue with phone'));
  await waitFor(t, find.byKey(const Key('phone-field')));
  if (shots) await shot(t, 'phone');
  await type(t, find.byKey(const Key('phone-field')), phone, keyboardShot: shots ? 'phone-keyboard' : null);
  await tapIt(t, find.text('Send code'));
  await waitFor(t, find.byKey(const Key('code-field')));
  if (shots) await shot(t, 'otp-keyboard');
  await t.enterText(find.byKey(const Key('code-field')), '123456');
  await waitFor(t, newUser ? find.text('Finish your profile') : find.byType(NavigationBar), timeout: 20);
}

Future<void> onboard(WidgetTester t, String name, String gender, {bool shots = true}) async {
  await waitFor(t, find.byKey(const Key('name-field')));
  if (shots) await shot(t, 'onboarding');
  await type(t, find.byKey(const Key('name-field')), name, keyboardShot: shots ? 'onboarding-keyboard' : null);
  await hideKeyboard(t);
  await tapIt(t, find.text(gender));
  if (shots) await shot(t, 'onboarding-filled');
  await tapIt(t, find.text('Save and continue'));
  await waitFor(t, find.byType(NavigationBar), timeout: 20);
}

Future<void> signOut(WidgetTester t, String who, {bool shots = true}) async {
  await tab(t, 'Profile');
  await waitFor(t, find.text('Log out'));
  if (shots) await shot(t, 'profile-$who');
  await tapIt(t, find.text('Log out'));
  await waitFor(t, find.text('Log out?'));
  if (shots && who == 'driver') await shot(t, 'logout-dialog');
  await tapIt(t, find.text('Log out').last); // the dialog's action (Cupertino on iOS)
  await waitFor(t, find.text('Continue with phone'));
}

Future<void> rate(WidgetTester t, String who, String sheetShot) async {
  await tapIt(t, find.text('Rate $who'));
  await waitFor(t, find.text('Submit rating'));
  await tapIt(t, find.byTooltip('5 stars'));
  await shot(t, sheetShot);
  await tapIt(t, find.text('Submit rating'));
  await waitFor(t, find.text('You rated 5 ★')); // my_rating (QA-09)
}
