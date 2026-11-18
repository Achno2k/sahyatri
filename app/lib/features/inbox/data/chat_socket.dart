import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/token_store.dart';
import 'chat_repository.dart';

/// The part of a web socket the chat needs. Tests swap in a fake.
abstract class LiveSocket {
  /// Completes once connected; throws when the handshake fails.
  Future<void> get ready;
  Stream<dynamic> get stream;
  Future<void> close();
}

typedef SocketConnector = LiveSocket Function(Uri uri);

class _WsSocket implements LiveSocket {
  // Pings let a silently dead link (phone slept, network switched) close the stream, which reconnects.
  _WsSocket(Uri uri) : _ch = IOWebSocketChannel.connect(uri, pingInterval: const Duration(seconds: 20));
  final WebSocketChannel _ch;

  @override
  Future<void> get ready => _ch.ready;
  @override
  Stream<dynamic> get stream => _ch.stream;
  @override
  Future<void> close() async => _ch.sink.close();
}

final socketConnectorProvider = Provider<SocketConnector>((ref) => _WsSocket.new);

/// Live chat socket, open while something listens to it.
final chatSocketProvider = Provider.autoDispose<ChatSocket>((ref) {
  final s = ChatSocket(
    api: ref.watch(apiClientProvider),
    tokens: ref.watch(tokenStoreProvider),
    connect: ref.watch(socketConnectorProvider),
  );
  ref.onDispose(s.dispose);
  s.start();
  return s;
});

/// Keeps one /ws connection up: reconnects with backoff, refreshes an expiring access token
/// before connecting (the server closes the socket at token expiry), and stops when signed out.
class ChatSocket {
  ChatSocket({required this.api, required this.tokens, required this.connect});

  final ApiClient api;
  final TokenStore tokens;
  final SocketConnector connect;

  final _messages = StreamController<Message>.broadcast();
  final _connected = StreamController<void>.broadcast();
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// Every message the server pushes, for any conversation.
  Stream<Message> get messages => _messages.stream;

  /// Every decoded frame, of any type (trip events: ride_trip, ride_location, passenger_location).
  Stream<Map<String, dynamic>> get events => _events.stream;

  /// Fires after each (re)connect: listeners fetch what they missed while offline.
  Stream<void> get connected => _connected.stream;

  bool _closed = false;
  LiveSocket? _sock;
  Timer? _timer;
  Completer<void>? _wait;

  void start() => unawaited(_run());

  void dispose() {
    _closed = true;
    _timer?.cancel();
    if (_wait?.isCompleted == false) _wait!.complete();
    unawaited(_sock?.close());
    _messages.close();
    _connected.close();
    _events.close();
  }

  Future<void> _run() async {
    var delay = const Duration(seconds: 1);
    while (!_closed) {
      try {
        final token = await _accessToken();
        if (token == null || _closed) return; // signed out
        final sock = _sock = connect(_uri(token));
        await sock.ready;
        if (_closed) return;
        delay = const Duration(seconds: 1);
        _connected.add(null);
        await for (final frame in sock.stream) {
          _onFrame(frame);
        }
      } catch (_) {
        // Offline, handshake rejected or dropped: retry below.
      }
      if (_closed) return;
      _wait = Completer();
      _timer = Timer(delay, _wait!.complete);
      await _wait!.future;
      delay = Duration(seconds: min(delay.inSeconds * 2, 30));
    }
  }

  void _onFrame(dynamic frame) {
    try {
      final j = jsonDecode(frame as String) as Map<String, dynamic>;
      _events.add(j);
      if (j['type'] == 'message') _messages.add(Message.fromJson(j['message'] as Map<String, dynamic>));
    } catch (_) {
      // Unknown or malformed frame: ignore.
    }
  }

  Uri _uri(String token) {
    final base = Uri.parse(api.dio.options.baseUrl);
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}/ws',
      queryParameters: {'access_token': token},
    );
  }

  /// Current access token, refreshed first when it expires within a minute. Null when signed out.
  Future<String?> _accessToken() async {
    final t = await tokens.read();
    if (t == null) return null;
    if (!_expiresSoon(t.access)) return t.access;
    return (await api.refresh())?.access;
  }

  static bool _expiresSoon(String jwt) {
    try {
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.')[1]))));
      final exp = DateTime.fromMillisecondsSinceEpoch((payload['exp'] as int) * 1000);
      return exp.isBefore(DateTime.now().add(const Duration(minutes: 1)));
    } catch (_) {
      return false; // not a JWT we can read: let the server decide
    }
  }
}
