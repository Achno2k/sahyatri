import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';
import '../../../core/auth/session.dart';
import '../data/chat_repository.dart';
import '../data/chat_socket.dart';

/// Caller's conversations, latest first. Keeps the chat socket open and reloads on every pushed message.
final conversationsProvider = FutureProvider.autoDispose<List<Conversation>>((ref) {
  final sub = ref.watch(chatSocketProvider).messages.listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
  return ref.watch(chatRepoProvider).list();
});

/// Signed-in user's id, to tell own messages from the other side's.
final meIdProvider = FutureProvider.autoDispose<String>((ref) async {
  ref.watch(sessionProvider);
  final me = (await ref.watch(apiClientProvider).get('/me')) as Map<String, dynamic>;
  return me['id'] as String;
});
