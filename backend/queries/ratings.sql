-- name: LockRatingBooking :one
SELECT b.id, b.passenger_id, b.status, r.driver_id, r.completed_at
FROM bookings b JOIN rides r ON r.id = b.ride_id WHERE b.id = $1 FOR UPDATE OF b;

-- name: InsertRating :one
INSERT INTO ratings (id, booking_id, rater_id, ratee_id, stars, comment) VALUES ($1, $2, $3, $4, $5, $6) RETURNING *;

-- name: CountBookingRatings :one
SELECT count(*) FROM ratings WHERE booking_id = $1;

-- name: RevealBookingRatings :many
UPDATE ratings SET revealed_at = now() WHERE booking_id = $1 AND revealed_at IS NULL RETURNING ratee_id;

-- name: LockUsers :exec
-- NO KEY UPDATE: does not conflict with the KEY SHARE locks rating inserts take on users (FKs),
-- so two reveals sharing a user wait for each other instead of deadlocking.
SELECT id FROM users WHERE id = ANY(@ids::uuid[]) ORDER BY id FOR NO KEY UPDATE;

-- name: RecomputeUserRating :exec
UPDATE users SET
  rating_avg   = (SELECT round(avg(x.stars), 1) FROM ratings x WHERE x.ratee_id = @id::uuid AND x.revealed_at IS NOT NULL),
  rating_count = (SELECT count(*) FROM ratings x WHERE x.ratee_id = @id::uuid AND x.revealed_at IS NOT NULL)
WHERE users.id = @id::uuid;
