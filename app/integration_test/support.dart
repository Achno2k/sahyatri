// Helpers shared by the integration tests (demo_path_test, duo_test).
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  await t.enterText(f.first, text);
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
