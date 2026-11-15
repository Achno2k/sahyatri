// iOS QA walk of the demo path as two users, against the running dev API.
//
// Run (host watcher takes the screenshots, see SHOT_DIR below):
//   flutter test integration_test/demo_path_test.dart -d <sim> \
//     --dart-define=RUN=01 --dart-define=SHOT_DIR=/abs/dir
//
// Screenshots: the app writes SHOT_DIR/req with a name and waits until the host
// removes it; the host runs `xcrun simctl io <sim> screenshot` in between, so the
// shots include the status bar, home indicator and the real keyboard.
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sahyatri/main.dart' as app;

import 'support.dart';


final driverPhone = '98765009${(int.parse(run) * 2).toString().padLeft(2, '0')}';
final riderPhone = '98765009${(int.parse(run) * 2 + 1).toString().padLeft(2, '0')}';
// Unique per run so search results from earlier runs never match.
const _tags = ['Alpha', 'Bravo', 'Cobalt', 'Delta', 'Ember', 'Falcon', 'Garnet', 'Harbor', 'Indigo', 'Jasper'];
final driverName = 'Arjun ${_tags[int.parse(run) % 10]}';
final riderName = 'Priya ${_tags[int.parse(run) % 10]}';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('demo path on iOS', (t) async {
    await const FlutterSecureStorage().deleteAll();
    app.main();
    await waitFor(t, find.text('Continue with phone'), timeout: 30);
    await shot(t, 'welcome');

    // ---- Driver: sign up, onboard, vehicle, publish.
    await signIn(t, driverPhone, newUser: true);
    await onboard(t, driverName, 'Male');
    await shot(t, 'search-home-driver');

    await tab(t, 'Publish');
    await waitFor(t, find.text('Add your vehicle first'));
    await shot(t, 'publish-no-vehicle');
    await tapIt(t, find.widgetWithText(FilledButton, 'Add vehicle'));
    await waitFor(t, find.byKey(const Key('Make')));
    await shot(t, 'vehicle-form-empty');
    await type(t, find.byKey(const Key('Make')), 'Maruti', keyboardShot: 'vehicle-form-keyboard');
    await type(t, find.byKey(const Key('Model')), 'Dzire');
    await type(t, find.byKey(const Key('Colour')), 'White');
    await type(t, find.byKey(const Key('Number plate')), 'RJ27CD${run}42');
    await hideKeyboard(t);
    await shot(t, 'vehicle-form-filled');
    await tapIt(t, find.widgetWithText(FilledButton, 'Save'));
    await waitFor(t, find.textContaining('Maruti Dzire'));
    await shot(t, 'vehicles-list');

    await tab(t, 'Publish');
    await waitFor(t, find.text('Seats to offer'));
    await shot(t, 'publish-empty');
    await pickPlace(t, 'LEAVING FROM', 'Ud', 'Udaipur', sheetShot: 'place-sheet');
    await pickPlace(t, 'GOING TO', 'Sh', 'Shimla');
    await tapIt(t, find.text('DEPARTURE'));
    // Tomorrow: approval requests close 5 hours before departure.
    await pickTomorrow(t, withTime: true);
    await type(t, find.byKey(const Key('price')), '650', keyboardShot: 'publish-price-keyboard');
    await hideKeyboard(t);
    await shot(t, 'publish-filled-top');
    await t.scrollUntilVisible(find.text('Publish ride'), 200, scrollable: find.byType(Scrollable).first);
    await shot(t, 'publish-filled-bottom');
    await tapIt(t, find.text('Publish ride'));
    await waitFor(t, find.text('Your ride is live'));
    await shot(t, 'ride-published');

    await signOut(t, 'driver');

    // ---- Passenger: sign up, search, request, pay.
    await signIn(t, riderPhone, newUser: true, shots: false);
    await onboard(t, riderName, 'Female', shots: false);
    await waitFor(t, find.text('Find rides'));
    await pickPlace(t, 'LEAVING FROM', 'Ud', 'Udaipur', field: find.text('LEAVING FROM'));
    await pickPlace(t, 'GOING TO', 'Sh', 'Shimla', field: find.text('GOING TO'));
    await tapIt(t, find.byWidgetPredicate((w) => w is Text && (w.semanticsLabel ?? '').startsWith('Date, ')));
    await pickTomorrow(t);
    await shot(t, 'search-filled');
    await tapIt(t, find.text('Find rides'));
    await waitFor(t, find.textContaining(driverName));
    await shot(t, 'search-results');
    await t.scrollUntilVisible(find.textContaining(driverName).first, 200, scrollable: find.byType(Scrollable).first);
    await tapIt(t, find.textContaining(driverName));
    await waitFor(t, find.textContaining('Request 1 seat'));
    await shot(t, 'ride-detail');

    // iOS back swipe from the left edge should pop the detail page.
    await t.timedDragFrom(const Offset(2, 400), const Offset(320, 0), const Duration(milliseconds: 300));
    await settle(t);
    final swipedBack = find.textContaining('Request 1 seat').evaluate().isEmpty;
    note('back swipe on ride detail popped: $swipedBack');
    await shot(t, 'after-back-swipe');
    if (swipedBack) {
      await tapIt(t, find.textContaining(driverName));
      await waitFor(t, find.textContaining('Request 1 seat'));
    }

    await tapIt(t, find.textContaining('Request 1 seat'));
    await waitFor(t, find.textContaining('Pay (test)'), timeout: 20);
    await shot(t, 'pay');
    await tapIt(t, find.textContaining('Pay (test)'));
    await waitFor(t, find.text('Message driver'), timeout: 20);
    await shot(t, 'paid');
    await tapIt(t, find.text('Message driver'));
    await waitFor(t, find.widgetWithText(TextField, 'Message'));
    await shot(t, 'chat-empty');
    await type(t, find.byType(TextField).last, 'Hi, can you pick me up at Udaipur bus stand?', keyboardShot: 'chat-keyboard');
    await tapIt(t, find.byTooltip('Send'));
    await waitFor(t, find.text('Hi, can you pick me up at Udaipur bus stand?'));
    await shot(t, 'chat-sent-keyboard');
    await hideKeyboard(t);

    await signOut(t, 'rider');

    // ---- Driver: accept, chat, complete, rate.
    await signIn(t, driverPhone, newUser: false, shots: false);
    await tab(t, 'Your rides');
    await tapIt(t, find.text('As driver'));
    await waitFor(t, find.textContaining('· 1 pending')); // pending_requests (QA-13)
    await shot(t, 'your-rides-driver');
    await tapIt(t, find.textContaining('Udaipur').first);
    await waitFor(t, find.text('Accept'));
    await shot(t, 'my-ride-request');
    await tapIt(t, find.text('Accept'));
    await waitFor(t, find.text('Mark completed (test)'));
    await shot(t, 'my-ride-accepted');

    await tab(t, 'Inbox');
    await waitFor(t, find.textContaining('Udaipur'));
    await shot(t, 'inbox-driver');
    await tapIt(t, find.textContaining('Udaipur').first);
    await waitFor(t, find.text('Hi, can you pick me up at Udaipur bus stand?'));
    await type(t, find.byType(TextField).last, 'Yes, be there 10 min early.');
    await tapIt(t, find.byTooltip('Send'));
    await waitFor(t, find.text('Yes, be there 10 min early.'));
    await hideKeyboard(t);
    await shot(t, 'chat-driver');

    await tab(t, 'Your rides');
    await tapIt(t, find.text('As driver'));
    await tapIt(t, find.textContaining('Udaipur').first);
    await waitFor(t, find.text('Mark completed (test)'));
    await t.scrollUntilVisible(find.text('Mark completed (test)'), 200, scrollable: find.byType(Scrollable).first);
    await tapIt(t, find.text('Mark completed (test)'));
    await waitFor(t, find.text('Rate $riderName'));
    await shot(t, 'my-ride-completed');
    await rate(t, riderName, 'rate-sheet-driver');

    await signOut(t, 'driver2', shots: false);

    // ---- Passenger: see booking, chat back, rate.
    await signIn(t, riderPhone, newUser: false, shots: false);
    await tab(t, 'Your rides');
    await waitFor(t, find.textContaining('Udaipur'));
    await shot(t, 'your-rides-rider');
    await tapIt(t, find.textContaining('Udaipur').first);
    await waitFor(t, find.text('Message driver'));
    await shot(t, 'booking-rider');
    await tapIt(t, find.text('Message driver'));
    await waitFor(t, find.text('Yes, be there 10 min early.'));
    await type(t, find.byType(TextField).last, 'Great, see you there');
    await tapIt(t, find.byTooltip('Send'));
    await waitFor(t, find.text('Great, see you there'));
    await hideKeyboard(t);
    await shot(t, 'chat-rider');
    await back(t);
    await waitFor(t, find.text('Rate $driverName'));
    await rate(t, driverName, 'rate-sheet-rider');
    await shot(t, 'booking-rated');
    await tab(t, 'Profile');
    await waitFor(t, find.text('Log out'));
    await shot(t, 'profile-rider-end');
    note('DONE');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
