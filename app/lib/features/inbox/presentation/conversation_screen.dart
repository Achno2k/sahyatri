import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/format.dart';
import '../../../core/theme.dart';
import '../../../core/widgets/ink_header.dart';
import '../application/inbox_providers.dart';
import '../application/thread_controller.dart';
import '../data/chat_repository.dart';

/// Opened from a ride: resolves (or creates) the passenger's conversation with its driver.
final _forRideProvider = FutureProvider.autoDispose.family<Conversation, String>(
  (ref, rideId) => ref.watch(chatRepoProvider).openForRide(rideId),
);

/// Opened by id without the inbox row at hand: find it in the caller's conversations.
final _byIdProvider = FutureProvider.autoDispose.family<Conversation, String>((ref, id) async {
  final list = await ref.watch(chatRepoProvider).list();
  return list.firstWhere(
    (c) => c.id == id,
    orElse: () => throw const ApiError(status: 404, code: 'not_found', message: 'This conversation is not available.'),
  );
});

String _openError(Object e) => switch (e) {
      ApiError(code: 'own_ride') => 'This is your own ride. Passengers who book it can message you.',
      ApiError(code: 'onboarding_required') => 'Finish setting up your profile to message drivers.',
      ApiError(code: 'rate_limited') => 'You have started too many new chats today. Try again tomorrow.',
      _ => '$e',
    };

String _sendError(ApiException e) => switch (e) {
      ApiError(code: 'rate_limited') => 'You are sending messages too fast. Wait a minute, then tap the message to retry.',
      _ => e.message,
    };

class ChatForRideScreen extends ConsumerWidget {
  const ChatForRideScreen({super.key, required this.rideId});
  final String rideId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Loader(
        value: ref.watch(_forRideProvider(rideId)),
        retry: () => ref.invalidate(_forRideProvider(rideId)),
      );
}

class ConversationScreen extends ConsumerWidget {
  const ConversationScreen({super.key, required this.id, this.initial});
  final String id;
  final Conversation? initial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (initial != null) return _ThreadView(conversation: initial!);
    return _Loader(value: ref.watch(_byIdProvider(id)), retry: () => ref.invalidate(_byIdProvider(id)));
  }
}

class _Loader extends StatelessWidget {
  const _Loader({required this.value, required this.retry});
  final AsyncValue<Conversation> value;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => switch (value) {
        AsyncData(:final value) => _ThreadView(conversation: value),
        AsyncError(:final error) => _plain(Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_openError(error), textAlign: TextAlign.center),
                  if (error is! ApiError || error.status >= 500 || error.code == 'not_found') ...[
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: retry, child: const Text('Try again')),
                  ],
                ]),
              ),
            )),
        _ => _plain(const Center(child: CircularProgressIndicator())),
      };

  static Widget _plain(Widget body) => Scaffold(
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [const InkHeader(title: 'Chat'), Expanded(child: body)]),
      );
}

class _ThreadView extends ConsumerStatefulWidget {
  const _ThreadView({required this.conversation});
  final Conversation conversation;

  @override
  ConsumerState<_ThreadView> createState() => _ThreadViewState();
}

class _ThreadViewState extends ConsumerState<_ThreadView> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    if (body.isEmpty) return;
    _text.clear();
    await _run((c) => c.send(body));
  }

  Future<void> _run(Future<void> Function(ThreadController) action) async {
    try {
      await action(ref.read(threadProvider(widget.conversation.id).notifier));
    } on ApiException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_sendError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.conversation;
    final meId = ref.watch(meIdProvider);
    final thread = ref.watch(threadProvider(c.id));
    final me = meId.valueOrNull;
    final state = thread.valueOrNull;
    final error = thread.error ?? meId.error;

    return Scaffold(
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkHeader(
          title: me == null ? 'Chat' : c.other(me).name,
          subtitle: '${c.ride.originName} → ${c.ride.destName} · ${rideDateTime(c.ride.departAt)}',
        ),
        Expanded(
          child: state != null && me != null
              ? _messageList(state, me)
              : error != null
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('$error', textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () {
                            ref.invalidate(threadProvider(c.id));
                            ref.invalidate(meIdProvider);
                          },
                          child: const Text('Try again'),
                        ),
                      ]),
                    )
                  : const Center(child: CircularProgressIndicator()),
        ),
        _composer(),
      ]),
    );
  }

  Widget _messageList(ThreadState s, String me) {
    if (s.messages.isEmpty && s.pending.isEmpty) {
      return Center(
        child: Text('Say hello and agree on the pickup point.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.muted)),
      );
    }
    final pending = s.pending.reversed.toList();
    final sent = s.messages.reversed.toList();
    // Reversed list: newest at the bottom and the view stays pinned there as messages arrive.
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      itemCount: pending.length + sent.length,
      itemBuilder: (_, i) {
        if (i < pending.length) {
          final p = pending[i];
          return _Bubble(
            body: p.body,
            mine: true,
            footer: p.failed ? 'Not sent. Tap to retry.' : 'Sending…',
            failed: p.failed,
            onTap: p.failed ? () => _run((c) => c.retry(p)) : null,
          );
        }
        final m = sent[i - pending.length];
        return _Bubble(body: m.body, mine: m.senderId == me, footer: rideTime(m.createdAt));
      },
    );
  }

  Widget _composer() => Container(
        decoration: const BoxDecoration(color: AppColors.card, border: Border(top: BorderSide(color: AppColors.line))),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  inputFormatters: [LengthLimitingTextInputFormatter(2000)],
                  decoration: InputDecoration(
                    hintText: 'Message',
                    isDense: true,
                    fillColor: AppColors.paper,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: AppColors.line)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: AppColors.line)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: const BorderSide(color: AppColors.ink)),
                  ),
                  onSubmitted: (_) => _send(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                tooltip: 'Send',
                style: IconButton.styleFrom(backgroundColor: AppColors.brand, foregroundColor: Colors.white, fixedSize: const Size(46, 46)),
                icon: const Icon(Icons.send_rounded, size: 20),
                onPressed: _send,
              ),
            ]),
          ),
        ),
      );
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.body, required this.mine, required this.footer, this.failed = false, this.onTap});
  final String body;
  final bool mine;
  final String footer;
  final bool failed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: mine ? AppColors.ink : AppColors.card,
            border: mine ? null : Border.all(color: AppColors.line),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(mine ? 16 : 4),
              bottomRight: Radius.circular(mine ? 4 : 16),
            ),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(body, style: t.bodyMedium?.copyWith(color: mine ? Colors.white : AppColors.ink)),
            const SizedBox(height: 2),
            Text(
              footer,
              style: t.labelSmall?.copyWith(
                color: failed ? AppColors.accentSoft : (mine ? AppColors.mutedOnInk : AppColors.muted),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
