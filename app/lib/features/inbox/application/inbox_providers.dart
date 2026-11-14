import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/auth/session.dart';
import '../data/chat_repository.dart';
import '../data/chat_socket.dart';

/// Caller's conversations, latest first. Keeps the chat socket open and reloads on every pushed
/// message and every (re)connect, since the server does not replay what was sent while offline.
final conversationsProvider = FutureProvider.autoDispose<List<Conversation>>((ref) {
  final socket = ref.watch(chatSocketProvider);
  final subs = [
    socket.messages.listen((_) => ref.invalidateSelf()),
    socket.connected.listen((_) => ref.invalidateSelf()),
  ];
  ref.onDispose(() {
    for (final s in subs) {
      s.cancel();
    }
  });
  return ref.watch(chatRepoProvider).list();
});

/// Signed-in user's id, to tell own messages from the other side's.
final meIdProvider = FutureProvider.autoDispose<String>((ref) async {
  ref.watch(sessionProvider);
  final me = (await ref.watch(apiClientProvider).get('/me')) as Map<String, dynamic>;
  return me['id'] as String;
});
