-- name: LockOtpPhone :exec
-- Serializes sends per phone so the cooldown and hourly limits hold under concurrent requests.
SELECT pg_advisory_xact_lock(hashtextextended('otp:' || @phone::text, 0));

-- name: LockOtpIP :exec
-- Taken after LockOtpPhone (fixed order, so no deadlock); makes the per-IP limit hold across phones.
SELECT pg_advisory_xact_lock(hashtextextended('otp-ip:' || host(sqlc.arg(ip)::inet), 0));

-- name: OtpPhoneStats :one
SELECT count(*) AS sends, COALESCE(max(created_at), 'epoch')::timestamptz AS last_at
FROM otp_challenges WHERE phone = $1 AND created_at > now() - interval '1 hour';

-- name: OtpIPSends :one
SELECT count(*) FROM otp_challenges WHERE request_ip = $1 AND created_at > now() - interval '1 hour';

-- name: InsertOtpChallenge :exec
INSERT INTO otp_challenges (id, phone, purpose, code_hash, expires_at, request_ip)
VALUES ($1, $2, $3, $4, now() + interval '5 minutes', $5);

-- name: ConsumeOtp :one
-- Verify and consume in one statement on the latest challenge for the phone and purpose.
-- No row: no usable code (expired, consumed, out of attempts, or superseded). ok=false: wrong code.
UPDATE otp_challenges SET
  attempts = attempts + 1,
  consumed_at = CASE WHEN otp_challenges.code_hash = @hash::text THEN now() END
WHERE id = (
  SELECT c.id FROM otp_challenges c WHERE c.phone = @phone AND c.purpose = @purpose
  ORDER BY c.created_at DESC, c.id DESC LIMIT 1
) AND consumed_at IS NULL AND expires_at > now() AND attempts < 5
RETURNING (consumed_at IS NOT NULL)::bool AS ok, attempts;

-- name: GetUserByPhone :one
SELECT * FROM users WHERE phone = $1;

-- name: CreateUser :one
INSERT INTO users (id, phone, phone_verified_at, name) VALUES ($1, $2, $3, $4) RETURNING *;

-- name: GetUserByIdentity :one
SELECT u.* FROM users u JOIN auth_identities i ON i.user_id = u.id
WHERE i.provider = $1 AND i.provider_uid = $2;

-- name: InsertIdentity :exec
INSERT INTO auth_identities (id, user_id, provider, provider_uid) VALUES ($1, $2, $3, $4);

-- name: SetUserPhone :one
UPDATE users SET phone = $2, phone_verified_at = now() WHERE id = $1 AND deleted_at IS NULL RETURNING *;

-- name: CreateSession :one
INSERT INTO sessions (id, user_id, platform, expires_at, last_used_at)
VALUES ($1, $2, $3, now() + interval '60 days', now()) RETURNING *;

-- name: InsertRefreshToken :exec
INSERT INTO refresh_tokens (id, session_id, token_hash) VALUES ($1, $2, $3);

-- name: GetRefreshTokenSession :one
SELECT session_id FROM refresh_tokens WHERE token_hash = $1;

-- name: LockSession :one
SELECT * FROM sessions WHERE id = $1 FOR UPDATE;

-- name: GetRefreshTokenState :one
SELECT id, consumed_at, retry_used,
  (consumed_at IS NOT NULL AND consumed_at > now() - interval '60 seconds')::bool AS in_retry_window
FROM refresh_tokens WHERE token_hash = $1;

-- name: ConsumeRefreshToken :exec
UPDATE refresh_tokens SET consumed_at = now() WHERE id = $1 AND consumed_at IS NULL;

-- name: UseRefreshRetry :exec
UPDATE refresh_tokens SET retry_used = true WHERE id = $1;

-- name: SlideSession :one
UPDATE sessions SET expires_at = now() + interval '60 days', last_used_at = now() WHERE id = $1 RETURNING *;

-- name: RevokeSession :exec
UPDATE sessions SET revoked_at = now() WHERE id = $1 AND user_id = $2 AND revoked_at IS NULL;

-- name: RevokeUserSessions :exec
UPDATE sessions SET revoked_at = now() WHERE user_id = $1 AND revoked_at IS NULL;
