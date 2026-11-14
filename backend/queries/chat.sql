-- name: LockChatPassenger :exec
-- Serializes conversation opens per passenger so the daily limit holds under concurrent requests.
SELECT pg_advisory_xact_lock(hashtextextended('conv:' || @passenger_id::text, 0));

-- name: GetChatRide :one
SELECT id, driver_id FROM rides WHERE id = $1;

-- name: GetConversationID :one
SELECT id FROM conversations WHERE ride_id = $1 AND passenger_id = $2;

-- name: CountConversationsSince :one
SELECT count(*) FROM conversations WHERE passenger_id = $1 AND created_at > now() - interval '1 day';

-- name: InsertConversation :exec
INSERT INTO conversations (id, ride_id, passenger_id) VALUES ($1, $2, $3);

-- name: ListConversations :many
-- The driver sees a conversation once it has a message.
SELECT c.id, c.last_seq, c.last_message_at,
  r.id AS ride_id, r.origin_name, r.dest_name, r.depart_at, r.status AS ride_status,
  p.id AS passenger_id, p.name AS passenger_name, p.photo_key AS passenger_photo_key,
  d.id AS driver_id, d.name AS driver_name, d.photo_key AS driver_photo_key,
  m.id AS msg_id, m.sender_id AS msg_sender_id, m.client_msg_id AS msg_client_msg_id, m.body AS msg_body, m.created_at AS msg_created_at
FROM conversations c
JOIN rides r ON r.id = c.ride_id
JOIN users p ON p.id = c.passenger_id
JOIN users d ON d.id = r.driver_id
LEFT JOIN messages m ON m.conversation_id = c.id AND m.seq = c.last_seq
WHERE (sqlc.narg(id)::uuid IS NULL OR c.id = sqlc.narg(id))
  AND (c.passenger_id = @user_id OR (r.driver_id = @user_id AND c.last_seq > 0))
ORDER BY c.last_message_at DESC NULLS LAST, c.created_at DESC, c.id DESC
LIMIT 200;

-- name: GetConversationParties :one
SELECT c.passenger_id, r.driver_id FROM conversations c JOIN rides r ON r.id = c.ride_id WHERE c.id = $1;

-- name: LockConversation :one
SELECT c.id, c.last_seq, c.passenger_id, r.driver_id
FROM conversations c JOIN rides r ON r.id = c.ride_id WHERE c.id = $1 FOR UPDATE OF c;

-- name: GetMessageByClientID :one
SELECT * FROM messages WHERE conversation_id = $1 AND sender_id = $2 AND client_msg_id = $3;

-- name: LockChatSender :exec
-- Serializes a sender's sends across conversations so the per-minute limit holds. Taken after the conversation lock.
SELECT pg_advisory_xact_lock(hashtextextended('msg:' || @sender_id::text, 0));

-- name: CountMessagesSince :one
-- shortcut: no index on messages.sender_id; add (sender_id, created_at) if this gets slow.
SELECT count(*) FROM messages WHERE sender_id = $1 AND created_at > now() - interval '1 minute';

-- name: InsertMessage :one
INSERT INTO messages (id, conversation_id, seq, sender_id, client_msg_id, body)
VALUES ($1, $2, $3, $4, $5, $6) RETURNING *;

-- name: SetConversationLast :exec
UPDATE conversations SET last_seq = $2, last_message_at = $3 WHERE id = $1;

-- name: ListMessages :many
SELECT * FROM messages WHERE conversation_id = $1 AND seq > $2 ORDER BY seq LIMIT $3;

-- name: GetChatBooking :one
SELECT b.ride_id, b.passenger_id, b.status, r.driver_id FROM bookings b JOIN rides r ON r.id = b.ride_id WHERE b.id = $1;

-- name: InsertConversationIfAbsent :exec
-- The UNIQUE (ride_id, passenger_id) constraint settles concurrent opens.
INSERT INTO conversations (id, ride_id, passenger_id) VALUES ($1, $2, $3) ON CONFLICT (ride_id, passenger_id) DO NOTHING;
