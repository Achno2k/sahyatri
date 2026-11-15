import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/routes.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../../search/presentation/ride_card.dart' show DriverAvatar;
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
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const InkHeader(title: 'Inbox', subtitle: 'Chats about your trips stay here'),
        Expanded(child: _body(context, ref, list, meId, error, t)),
      ]),
    );
  }

  Widget _body(BuildContext context, WidgetRef ref, List<Conversation>? list, AsyncValue<String> meId, Object? error, TextTheme t) {
    return list != null && meId.hasValue
          ? RefreshIndicator(
              onRefresh: () => ref.refresh(conversationsProvider.future),
              child: list.isEmpty
                  ? ListView(padding: const EdgeInsets.fromLTRB(28, 64, 28, 28), children: [
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: const BoxDecoration(color: AppColors.lineSoft, shape: BoxShape.circle),
                          child: const Icon(Icons.chat_bubble_outline, color: AppColors.ink, size: 28),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text('No chats yet', style: t.headlineSmall, textAlign: TextAlign.center),
                      const SizedBox(height: 6),
                      Text(
                        'Chats with your drivers and passengers show up here. As a passenger, message the driver from a ride.',
                        style: t.bodyMedium?.copyWith(color: AppColors.muted),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Center(child: TextButton(onPressed: () => context.go(Routes.search), child: const Text('Find a ride'))),
                    ])
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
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
              : const Center(child: CircularProgressIndicator());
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
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          await context.push(Routes.conversation(c.id), extra: c);
          ref.invalidate(conversationsProvider);
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            DriverAvatar(name: other.name, radius: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(other.name, style: t.titleSmall)),
                  if (c.lastMessageAt != null) Text(_when(c.lastMessageAt!), style: t.bodySmall),
                ]),
                const SizedBox(height: 2),
                Text('${c.ride.originName} → ${c.ride.destName} · ${rideDate(c.ride.departAt)}', style: t.bodySmall),
                const SizedBox(height: 6),
                Text(
                  last == null ? 'No messages yet' : '${last.senderId == meId ? 'You: ' : ''}${last.body}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodyMedium?.copyWith(color: last == null ? AppColors.muted : null),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  static String _when(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final today = local.year == now.year && local.month == now.month && local.day == now.day;
    return today ? rideTime(at) : rideDate(at);
  }
}
