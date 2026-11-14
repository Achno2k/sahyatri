import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahyatri/core/api/api_client.dart';
import 'package:sahyatri/core/router.dart';
import 'package:sahyatri/features/inbox/data/chat_socket.dart';
import 'package:sahyatri/main.dart';

import '../../support/app_harness.dart';
import '../../support/fake_api.dart';

class FakeSocket implements LiveSocket {
  FakeSocket(this.uri);
  final Uri uri;
  final _ctl = StreamController<dynamic>();

  @override
  Future<void> get ready async {}
  @override
  Stream<dynamic> get stream => _ctl.stream;
  @override
  Future<void> close() async => _ctl.close();

  void push(Map<String, Object?> message) => _ctl.add(jsonEncode({'type': 'message', 'message': message}));
}

/// Like pumpApp, plus a fake web socket. Signed in as u1 (passenger in every fixture).
Future<(ProviderContainer, List<FakeSocket>)> pumpChat(WidgetTester tester, FakeApi api) async {
  FlutterSecureStorage.setMockInitialValues({'access_token': 'a1', 'refresh_token': 'r1'});
  final sockets = <FakeSocket>[];
  final container = ProviderContainer(overrides: [
    apiClientProvider.overrideWith(
      (ref) => ApiClient(baseUrl: 'http://test/v1', tokens: ref.watch(tokenStoreProvider), adapter: api),
    ),
    socketConnectorProvider.overrideWithValue((uri) {
      final s = FakeSocket(uri);
      sockets.add(s);
      return s;
    }),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const SahyatriApp()));
  await tester.pumpAndSettle();
  return (container, sockets);
}

const driver = {'id': 'u2', 'name': 'Ravi Kumar', 'photo_url': null};
const passenger = {'id': 'u1', 'name': 'Aditya Patel', 'photo_url': null};

Map<String, Object?> msg(int seq, {String sender = 'u2', String? cid, String body = 'hi'}) => {
      'id': 'm$seq',
      'conversation_id': 'c1',
      'seq': seq,
      'sender_id': sender,
      'client_msg_id': cid ?? 'cid$seq',
      'body': body,
      'created_at': '2026-11-14T10:0$seq:00Z',
    };

Map<String, Object?> conversation({Map<String, Object?>? last}) => {
      'id': 'c1',
      'ride': {
        'id': 'r1',
        'origin_name': 'Pune',
        'dest_name': 'Mumbai',
        'depart_at': '2026-11-20T03:30:00Z',
        'status': 'scheduled',
      },
      'passenger': passenger,
      'driver': driver,
      'last_seq': last?['seq'] ?? 0,
      'last_message': last,
      'last_message_at': last?['created_at'],
    };

/// Answers GET messages from [history] by after_seq.
FakeHandler messagesFrom(List<Map<String, Object?>> history) => (r) {
      final after = int.parse('${r.queryParameters['after_seq']}');
      return (200, {'items': history.where((m) => (m['seq'] as int) > after).toList()});
    };

List<int?> afterSeqs(FakeApi api) => [
      for (final r in api.calls)
        if (r.method == 'GET' && r.path == '/conversations/c1/messages') int.parse('${r.queryParameters['after_seq']}'),
    ];

/// The list stays on screen while it reloads, so nothing schedules a frame: advance the clock too.
Future<void> settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

Future<void> openRideChat(WidgetTester tester, ProviderContainer c) async {
  unawaited(c.read(routerProvider).push(Routes.chatForRide('r1')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('inbox lists conversations with the other person and last message', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'GET /conversations': (_) => (200, {'items': [conversation(last: msg(3, body: 'See you at 9'))]}),
      'GET /conversations/c1/messages': messagesFrom([msg(3, body: 'See you at 9')]),
    });
    await pumpChat(tester, api);
    await tester.tap(navLabel('Inbox'));
    await tester.pumpAndSettle();

    expect(find.text('Ravi Kumar'), findsOneWidget);
    expect(find.textContaining('Pune → Mumbai'), findsOneWidget);
    expect(find.text('See you at 9'), findsOneWidget);

    await tester.tap(find.text('Ravi Kumar'));
    await tester.pumpAndSettle();
    expect(find.text('See you at 9'), findsOneWidget);
    expect(afterSeqs(api), [0]);
  });

  testWidgets('inbox reloads on pushed messages and after a reconnect, on one socket at a time', (tester) async {
    var items = [conversation(last: msg(1, body: 'first'))];
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'GET /conversations': (_) => (200, {'items': items}),
    });
    final (_, sockets) = await pumpChat(tester, api);
    await tester.tap(navLabel('Inbox'));
    await tester.pumpAndSettle();
    expect(find.text('first'), findsOneWidget);
    var loads = api.count('GET /conversations');

    items = [conversation(last: msg(2, body: 'second'))];
    sockets.single.push(msg(2, body: 'second'));
    await settle(tester);
    expect(find.text('second'), findsOneWidget);
    expect(api.count('GET /conversations'), ++loads);
    expect(sockets, hasLength(1));

    // A message arrives while the socket is down: the reconnect reloads the list.
    await sockets.single.close();
    items = [conversation(last: msg(3, body: 'while offline'))];
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(sockets, hasLength(2));
    expect(find.text('while offline'), findsOneWidget);
  });

  testWidgets('empty inbox shows a hint', (tester) async {
    await pumpChat(tester, FakeApi({
      'GET /me': (_) => (200, meJson()),
      'GET /conversations': (_) => (200, {'items': []}),
    }));
    await tester.tap(navLabel('Inbox'));
    await tester.pumpAndSettle();
    expect(find.text('Chats with your drivers and passengers show up here. As a passenger, message the driver from a ride.'), findsOneWidget);
  });

  testWidgets('message driver from a ride: opens the conversation, sends with a uuid client_msg_id', (tester) async {
    final history = [msg(1, body: 'Hello')];
    final sent = <Map<String, dynamic>>[];
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (200, conversation(last: history.last)),
      'GET /conversations/c1/messages': messagesFrom(history),
      'POST /conversations/c1/messages': (r) {
        final body = Map<String, dynamic>.from(r.data as Map);
        sent.add(body);
        final m = msg(history.length + 1, sender: 'u1', cid: body['client_msg_id'] as String, body: body['body'] as String);
        history.add(m);
        return (201, m);
      },
    });
    final (c, sockets) = await pumpChat(tester, api);
    await openRideChat(tester, c);

    expect(find.text('Ravi Kumar'), findsOneWidget);
    expect(find.text('Hello'), findsOneWidget);
    expect(sockets.single.uri.toString(), 'ws://test/v1/ws?access_token=a1');

    await tester.enterText(find.byType(TextField), '  On my way  ');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(sent.single['body'], 'On my way');
    expect(RegExp(r'^[0-9a-f-]{36}$').hasMatch(sent.single['client_msg_id'] as String), isTrue);
    expect(find.text('On my way'), findsOneWidget);
    expect(find.text('Sending…'), findsNothing);

    // The server also pushes our own message over the socket: shown once.
    sockets.single.push(history.last);
    await tester.pumpAndSettle();
    expect(find.text('On my way'), findsOneWidget);
  });

  testWidgets('driver cannot open a chat on their own ride', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (409, envelope('own_ride', 'own ride')),
    });
    final (c, _) = await pumpChat(tester, api);
    await openRideChat(tester, c);
    expect(find.text('This is your own ride. Passengers who book it can message you.'), findsOneWidget);
  });

  testWidgets('live messages: dedupe by seq, gap and reconnect fetch after the last seq', (tester) async {
    final history = [msg(1, body: 'one')];
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (200, conversation(last: history.last)),
      'GET /conversations/c1/messages': messagesFrom(history),
    });
    final (c, sockets) = await pumpChat(tester, api);
    await openRideChat(tester, c);
    final initialFetches = afterSeqs(api).length;

    // Next seq: shown straight from the socket, no fetch. Repeat push: still once.
    history.add(msg(2, body: 'two'));
    sockets.single.push(history.last);
    sockets.single.push(history.last);
    await tester.pumpAndSettle();
    expect(find.text('two'), findsOneWidget);
    expect(afterSeqs(api).length, initialFetches);

    // Seq 4 skips 3: fetch everything after 2.
    history.addAll([msg(3, body: 'three'), msg(4, body: 'four')]);
    sockets.single.push(history.last);
    await tester.pumpAndSettle();
    expect(afterSeqs(api).last, 2);
    expect(find.text('three'), findsOneWidget);
    expect(find.text('four'), findsOneWidget);

    // Socket drops; a message arrives while offline; reconnect fetches after 4.
    await sockets.single.close();
    history.add(msg(5, body: 'five'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(sockets.length, 2);
    expect(afterSeqs(api).last, 4);
    expect(find.text('five'), findsOneWidget);
    for (final b in ['one', 'two', 'three', 'four', 'five']) {
      expect(find.text(b), findsOneWidget);
    }
  });

  testWidgets('failed send keeps the message and retries with the same client_msg_id', (tester) async {
    final ids = <String>[];
    var fail = true;
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (200, conversation()),
      'GET /conversations/c1/messages': (_) => (200, {'items': []}),
      'POST /conversations/c1/messages': (r) {
        final body = Map<String, dynamic>.from(r.data as Map);
        ids.add(body['client_msg_id'] as String);
        if (fail) return (429, envelope('rate_limited', 'slow down'));
        return (201, msg(1, sender: 'u1', cid: ids.last, body: body['body'] as String));
      },
    });
    final (c, _) = await pumpChat(tester, api);
    await openRideChat(tester, c);
    expect(find.text('Say hello and agree on the pickup point.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Hi');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(find.text('Not sent. Tap to retry.'), findsOneWidget);
    expect(find.textContaining('sending messages too fast'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('Hi'));
    await tester.pumpAndSettle();
    expect(ids, hasLength(2));
    expect(ids[1], ids[0]);
    expect(find.text('Not sent. Tap to retry.'), findsNothing);
    expect(find.text('Hi'), findsOneWidget);
  });

  testWidgets('sent message shows even when the gap fetch after it fails', (tester) async {
    final history = [msg(1, body: 'one')];
    var offline = false;
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (200, conversation(last: history.last)),
      'GET /conversations/c1/messages': (r) => offline ? (503, envelope('unavailable', 'down')) : messagesFrom(history)(r),
      'POST /conversations/c1/messages': (r) {
        final body = Map<String, dynamic>.from(r.data as Map);
        // Seq 2 from the driver was missed; ours lands at 3.
        history.addAll([msg(2, body: 'two'), msg(3, sender: 'u1', cid: body['client_msg_id'] as String, body: 'Mine')]);
        return (201, history.last);
      },
    });
    final (c, sockets) = await pumpChat(tester, api);
    await openRideChat(tester, c);

    offline = true;
    await tester.enterText(find.byType(TextField), 'Mine');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(find.text('Mine'), findsOneWidget);
    expect(find.text('Sending…'), findsNothing);
    expect(find.text('two'), findsNothing);

    // Back online: the reconnect fills the gap from seq 1.
    offline = false;
    await sockets.single.close();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(afterSeqs(api).last, 1);
    expect(find.text('two'), findsOneWidget);
    expect(find.text('Mine'), findsOneWidget);
  });

  testWidgets('chat pushed from another tab pops back to it', (tester) async {
    final api = FakeApi({
      'GET /me': (_) => (200, meJson()),
      'POST /rides/r1/conversation': (_) => (200, conversation()),
      'GET /conversations/c1/messages': (_) => (200, {'items': []}),
    });
    final (c, _) = await pumpChat(tester, api);
    final router = c.read(routerProvider);
    expect(router.state.matchedLocation, Routes.search);

    await openRideChat(tester, c);
    expect(find.text('Ravi Kumar'), findsOneWidget);

    router.pop();
    await tester.pumpAndSettle();
    expect(router.state.matchedLocation, Routes.search);
    expect(find.text('Ravi Kumar'), findsNothing);
  });
}
