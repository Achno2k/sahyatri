import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_exception.dart';
import '../data/chat_repository.dart';
import '../data/chat_socket.dart';

/// A message the user typed that the server has not confirmed yet.
class PendingMessage {
  PendingMessage(this.clientMsgId, this.body);
  final String clientMsgId;
  final String body;
  bool failed = false;
}

class ThreadState {
  const ThreadState(this.messages, this.pending);

  /// Confirmed messages, ascending by seq, no duplicates.
  final List<Message> messages;
  final List<PendingMessage> pending;
}

final threadProvider =
    AsyncNotifierProvider.autoDispose.family<ThreadController, ThreadState, String>(ThreadController.new);

/// One conversation's messages. Loads history, merges live socket pushes and send results by seq,
/// and fetches `after_seq` on every reconnect or when a pushed seq skips ahead.
class ThreadController extends AutoDisposeFamilyAsyncNotifier<ThreadState, String> {
  final _bySeq = SplayTreeMap<int, Message>();
  final _pending = <PendingMessage>[];
  bool _disposed = false;
  Future<void>? _catchingUp;
  bool _again = false;

  /// Every message up to this seq is loaded; fetches continue from here.
  int _synced = 0;

  ChatRepository get _repo => ref.read(chatRepoProvider);

  @override
  Future<ThreadState> build(String id) async {
    _bySeq.clear();
    _synced = 0;
    _disposed = false;
    final socket = ref.watch(chatSocketProvider);
    final subs = [
      socket.messages.where((m) => m.conversationId == id).listen(_merge),
      socket.connected.listen((_) => _catchUp()),
    ];
    ref.onDispose(() {
      _disposed = true;
      for (final s in subs) {
        s.cancel();
      }
    });
    await _fetchAfterLast();
    return _snapshot();
  }

  /// Send [body]; shows at once as pending. Throws [ApiException] after marking it failed.
  Future<void> send(String body) => _post(PendingMessage(const Uuid().v4(), body), add: true);

  /// Resend a failed message with the same client_msg_id, so the server never stores it twice.
  Future<void> retry(PendingMessage p) => _post(p..failed = false);

  Future<void> _post(PendingMessage p, {bool add = false}) async {
    if (add) _pending.add(p);
    _emit();
    try {
      _merge(await _repo.send(arg, p.clientMsgId, p.body));
    } on ApiException {
      p.failed = true;
      _emit();
      rethrow;
    }
  }

  /// Show a confirmed message at once. A seq gap means something was missed: fetch it too.
  void _merge(Message m) {
    if (_disposed) return;
    _add(m);
    _emit();
    if (m.seq == _synced + 1) {
      _synced = m.seq;
    } else if (m.seq > _synced + 1) {
      _catchUp();
    }
  }

  void _add(Message m) {
    _bySeq[m.seq] = m;
    _pending.removeWhere((p) => p.clientMsgId == m.clientMsgId);
  }

  /// One fetch at a time; a request during a fetch runs one more after it.
  Future<void> _catchUp() async {
    if (_catchingUp != null) {
      _again = true;
      return _catchingUp;
    }
    _catchingUp = () async {
      do {
        _again = false;
        try {
          await _fetchAfterLast();
        } on ApiException {
          return; // offline: the next reconnect tries again
        }
      } while (_again && !_disposed);
    }();
    try {
      await _catchingUp;
    } finally {
      _catchingUp = null;
    }
    _emit();
  }

  Future<void> _fetchAfterLast() async {
    while (!_disposed) {
      final page = await _repo.messages(arg, afterSeq: _synced);
      page.forEach(_add);
      if (page.isNotEmpty && page.last.seq > _synced) _synced = page.last.seq;
      if (page.length < ChatRepository.pageSize) return;
    }
  }

  ThreadState _snapshot() => ThreadState(_bySeq.values.toList(), List.of(_pending));

  void _emit() {
    if (!_disposed) state = AsyncData(_snapshot());
  }
}
