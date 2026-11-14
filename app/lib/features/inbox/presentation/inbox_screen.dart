import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../application/inbox_providers.dart';
import '../data/chat_repository.dart';

class InboxScreen extends ConsumerWidget {
  const InboxScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conversations = ref.watch(conversationsProvider);
    final meId = ref.watch(meIdProvider);
    final list = conversations.valueOrNull;
    final error = conversations.error ?? meId.error;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Inbox')),
      body: list != null && meId.hasValue
          ? RefreshIndicator(
              onRefresh: () => ref.refresh(conversationsProvider.future),
              child: list.isEmpty
                  ? ListView(children: [
                      Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(
                          'No messages yet. Message a driver from a ride to start a chat.',
                          style: t.bodyMedium?.copyWith(color: AppColors.muted),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ])
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const Divider(),
                      itemBuilder: (_, i) => _ConversationTile(conversation: list[i], meId: meId.value!),
                    ),
            )
          : error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('$error', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: () {
                        ref.invalidate(conversationsProvider);
                        ref.invalidate(meIdProvider);
                      },
                      child: const Text('Try again'),
                    ),
                  ]),
                )
              : const Center(child: CircularProgressIndicator()),
    );
  }
}

class _ConversationTile extends ConsumerWidget {
  const _ConversationTile({required this.conversation, required this.meId});
  final Conversation conversation;
  final String meId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = conversation;
    final other = c.other(meId);
    final last = c.lastMessage;
    final t = Theme.of(context).textTheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: CircleAvatar(
        backgroundColor: AppColors.lineSoft,
        foregroundColor: AppColors.ink,
        child: Text(other.name.isEmpty ? '?' : other.name.characters.first.toUpperCase()),
      ),
      title: Text(other.name, style: t.titleSmall),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${c.ride.originName} → ${c.ride.destName} · ${rideDate(c.ride.departAt)}', style: t.bodySmall),
        Text(
          last == null ? 'No messages yet' : '${last.senderId == meId ? 'You: ' : ''}${last.body}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.bodyMedium?.copyWith(color: last == null ? AppColors.muted : null),
        ),
      ]),
      trailing: c.lastMessageAt == null ? null : Text(_when(c.lastMessageAt!), style: t.bodySmall),
      onTap: () async {
        await context.push(Routes.conversation(c.id), extra: c);
        ref.invalidate(conversationsProvider);
      },
    );
  }

  static String _when(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final today = local.year == now.year && local.month == now.month && local.day == now.day;
    return today ? rideTime(at) : rideDate(at);
  }
}
