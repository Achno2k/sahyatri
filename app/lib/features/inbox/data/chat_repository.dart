import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

class UserSummary {
  UserSummary.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        name = j['name'] as String,
        photoUrl = j['photo_url'] as String?;

  final String id;
  final String name;
  final String? photoUrl;
}

class ChatRide {
  ChatRide.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        originName = j['origin_name'] as String,
        destName = j['dest_name'] as String,
        departAt = DateTime.parse(j['depart_at'] as String),
        status = j['status'] as String;

  final String id;
  final String originName;
  final String destName;
  final DateTime departAt;
  final String status;
}

class Message {
  Message.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        conversationId = j['conversation_id'] as String,
        seq = j['seq'] as int,
        senderId = j['sender_id'] as String,
        clientMsgId = j['client_msg_id'] as String,
        body = j['body'] as String,
        createdAt = DateTime.parse(j['created_at'] as String);

  final String id;
  final String conversationId;
  final int seq;
  final String senderId;
  final String clientMsgId;
  final String body;
  final DateTime createdAt;
}

class Conversation {
  Conversation.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        ride = ChatRide.fromJson(j['ride'] as Map<String, dynamic>),
        passenger = UserSummary.fromJson(j['passenger'] as Map<String, dynamic>),
        driver = UserSummary.fromJson(j['driver'] as Map<String, dynamic>),
        lastSeq = j['last_seq'] as int,
        lastMessage = j['last_message'] == null ? null : Message.fromJson(j['last_message'] as Map<String, dynamic>),
        lastMessageAt = j['last_message_at'] == null ? null : DateTime.parse(j['last_message_at'] as String);

  final String id;
  final ChatRide ride;
  final UserSummary passenger;
  final UserSummary driver;
  final int lastSeq;
  final Message? lastMessage;
  final DateTime? lastMessageAt;

  /// The person [meId] is talking to.
  UserSummary other(String meId) => meId == driver.id ? passenger : driver;
}

final chatRepoProvider = Provider<ChatRepository>((ref) => ChatRepository(ref.watch(apiClientProvider)));

/// Chat endpoints. Every call throws [ApiException] only.
class ChatRepository {
  ChatRepository(this._api);
  final ApiClient _api;

  static const pageSize = 100;

  Future<List<Conversation>> list() async {
    final body = (await _api.get('/conversations')) as Map<String, dynamic>;
    return [for (final c in body['items'] as List) Conversation.fromJson(c as Map<String, dynamic>)];
  }

  /// Passenger opens (or gets) the conversation with the ride's driver.
  Future<Conversation> openForRide(String rideId) async =>
      Conversation.fromJson((await _api.post('/rides/$rideId/conversation')) as Map<String, dynamic>);

  /// POST /bookings/{id}/conversation: the chat for one booking, from the driver's or the passenger's side.
  Future<Conversation> openForBooking(String bookingId) async =>
      Conversation.fromJson((await _api.post('/bookings/$bookingId/conversation')) as Map<String, dynamic>);

  Future<List<Message>> messages(String conversationId, {required int afterSeq}) async {
    final body = (await _api.get(
      '/conversations/$conversationId/messages',
      query: {'after_seq': afterSeq, 'limit': pageSize},
    )) as Map<String, dynamic>;
    return [for (final m in body['items'] as List) Message.fromJson(m as Map<String, dynamic>)];
  }

  /// Repeating [clientMsgId] returns the stored message, so retries never duplicate.
  Future<Message> send(String conversationId, String clientMsgId, String body) async => Message.fromJson(
        (await _api.post('/conversations/$conversationId/messages', data: {'client_msg_id': clientMsgId, 'body': body}))
            as Map<String, dynamic>,
      );
}
