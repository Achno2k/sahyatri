-- name: ListPushTokens :many
SELECT DISTINCT fcm_token::text FROM sessions
WHERE user_id = $1 AND fcm_token IS NOT NULL AND revoked_at IS NULL AND expires_at > now();
