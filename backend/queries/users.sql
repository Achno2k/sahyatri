-- name: GetUser :one
SELECT * FROM users WHERE id = $1 AND deleted_at IS NULL;

-- name: IsOnboarded :one
SELECT (onboarded_at IS NOT NULL)::bool FROM users WHERE id = $1 AND deleted_at IS NULL;

-- name: PatchUser :one
UPDATE users SET
  name   = COALESCE(sqlc.narg(name), name),
  gender = COALESCE(sqlc.narg(gender), gender),
  email  = CASE WHEN @set_email::bool THEN sqlc.narg(email) ELSE email END,
  dob    = CASE WHEN @set_dob::bool THEN sqlc.narg(dob) ELSE dob END,
  bio    = CASE WHEN @set_bio::bool THEN sqlc.narg(bio) ELSE bio END
WHERE id = @id AND deleted_at IS NULL
RETURNING *;

-- name: SetPhotoKey :exec
UPDATE users SET photo_key = $2 WHERE id = $1 AND deleted_at IS NULL;

-- name: ClearFcmToken :exec
-- A device token belongs to one session; drop it from others (e.g. another account on the same phone).
UPDATE sessions SET fcm_token = NULL WHERE fcm_token = @fcm_token AND id <> @session_id;

-- name: SetFcmToken :exec
UPDATE sessions SET fcm_token = $3 WHERE id = $1 AND user_id = $2;

-- name: ListRatingsReceived :many
SELECT r.id, r.stars, r.comment, r.created_at, u.id AS rater_id, u.name AS rater_name, u.photo_key AS rater_photo_key
FROM ratings r JOIN users u ON u.id = r.rater_id
WHERE r.ratee_id = @ratee_id AND r.revealed_at IS NOT NULL
  AND (NOT @has_cursor::bool OR (r.created_at, r.id) < (@cursor_at::timestamptz, @cursor_id::uuid))
ORDER BY r.created_at DESC, r.id DESC
LIMIT @lim;
