-- name: LockPassengerForBooking :exec
-- Serializes one passenger's requests (hold count, idempotency) without locking the users row.
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(passenger_id)::uuid::text, 0));

-- name: LockRideForBooking :one
SELECT id, driver_id, depart_at, duration_s, seats_total, seats_left, price_paise, fee_paise, booking_mode, status, heading_at
FROM rides WHERE id = $1 FOR UPDATE;

-- name: AdjustRideSeats :exec
UPDATE rides SET seats_left = seats_left + sqlc.arg(delta)::int WHERE id = sqlc.arg(id);

-- name: CancelRide :exec
UPDATE rides SET status = 'cancelled', cancelled_at = $2 WHERE id = $1;

-- name: StartRide :exec
UPDATE rides SET status = 'in_progress', started_at = sqlc.arg(at)::timestamptz, heading_at = COALESCE(heading_at, sqlc.arg(at)::timestamptz)
WHERE id = sqlc.arg(id);

-- name: ListConfirmedRideBookings :many
SELECT id, passenger_id FROM bookings WHERE ride_id = $1 AND status = 'confirmed' ORDER BY id;

-- name: CompleteRide :exec
UPDATE rides SET status = 'completed', completed_at = $2 WHERE id = $1;

-- name: CompleteRideBookings :exec
UPDATE bookings SET status = 'completed', closed_at = $2 WHERE ride_id = $1 AND status = 'confirmed';

-- name: GetBookingRideID :one
SELECT ride_id FROM bookings WHERE id = $1;

-- name: LockBooking :one
SELECT * FROM bookings WHERE id = $1 FOR UPDATE;

-- name: LockLiveRideBookings :many
SELECT * FROM bookings
WHERE ride_id = $1 AND status IN ('awaiting_payment', 'pending_approval', 'confirmed')
ORDER BY id FOR UPDATE;

-- name: GetBookingByIdemKey :one
SELECT * FROM bookings WHERE passenger_id = $1 AND idempotency_key = $2;

-- name: CountUnpaidHolds :one
SELECT count(*) FROM bookings WHERE passenger_id = $1 AND status = 'awaiting_payment';

-- name: HasLiveBooking :one
SELECT EXISTS (
  SELECT 1 FROM bookings
  WHERE ride_id = $1 AND passenger_id = $2 AND status IN ('awaiting_payment', 'pending_approval', 'confirmed')
) AS ok;

-- name: InsertBooking :one
-- Fee on: awaiting_payment with a hold. Fee off: pending_approval (approval_expires_at) or confirmed (confirmed_at), no hold.
INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at,
  approval_expires_at, confirmed_at, idempotency_key, request_hash)
VALUES (@id, @ride_id, @passenger_id, @seats, @seat_price_paise, @fee_total_paise, @status, sqlc.narg(hold_expires_at),
  sqlc.narg(approval_expires_at), sqlc.narg(confirmed_at), @idempotency_key, @request_hash)
RETURNING *;

-- name: SetBookingPaid :exec
UPDATE bookings
SET status = sqlc.arg(status), paid_at = sqlc.arg(at)::timestamptz, confirmed_at = sqlc.narg(confirmed_at), approval_expires_at = sqlc.narg(approval_expires_at)
WHERE id = sqlc.arg(id);

-- name: SetBookingConfirmed :exec
UPDATE bookings SET status = 'confirmed', confirmed_at = $2 WHERE id = $1;

-- name: CloseBooking :exec
UPDATE bookings
SET status = sqlc.arg(status), closed_at = sqlc.arg(at)::timestamptz, cancelled_by = sqlc.narg(cancelled_by), cancel_reason = sqlc.narg(cancel_reason)
WHERE id = sqlc.arg(id);

-- name: InsertPaymentOrder :one
INSERT INTO payment_orders (id, booking_id, payer_id, amount_paise) VALUES ($1, $2, $3, $4) RETURNING *;

-- name: GetPaymentOrderByBooking :one
SELECT * FROM payment_orders WHERE booking_id = $1;

-- name: LockPaymentOrder :one
SELECT * FROM payment_orders WHERE id = $1 FOR UPDATE;

-- name: SetPaymentOrderCreated :exec
UPDATE payment_orders SET gateway_order_id = $2, status = 'created' WHERE id = $1 AND status = 'creating';

-- name: SetPaymentOrderPaid :exec
UPDATE payment_orders SET status = 'paid' WHERE id = $1;

-- name: InsertCapturedAttempt :one
-- Returns no row when this gateway payment was already recorded (verify and webhook both deliver it).
INSERT INTO payment_attempts (id, order_id, gateway_payment_id, amount_paise, status, captured_at)
VALUES ($1, $2, $3, $4, 'captured', $5)
ON CONFLICT (gateway_payment_id) DO NOTHING
RETURNING *;

-- name: GetFundingAttempt :one
-- The captured payment that paid for the booking and has not been refunded.
SELECT pa.* FROM payment_attempts pa
JOIN payment_orders po ON po.id = pa.order_id
WHERE po.booking_id = $1 AND pa.status = 'captured'
  AND NOT EXISTS (SELECT 1 FROM refunds rf WHERE rf.payment_attempt_id = pa.id)
ORDER BY pa.captured_at, pa.id
LIMIT 1;

-- name: InsertRefund :one
INSERT INTO refunds (id, payment_attempt_id, booking_id, amount_paise, reason, next_retry_at)
VALUES ($1, $2, $3, $4, $5, $6)
RETURNING *;

-- name: ListPassengerBookingIDs :many
-- shortcut: capped at 200 with no pagination (spec has none); add keyset paging if lists grow.
SELECT b.id FROM bookings b JOIN rides r ON r.id = b.ride_id
WHERE b.passenger_id = sqlc.arg(passenger_id) AND b.status::text = ANY(sqlc.arg(statuses)::text[])
ORDER BY
  CASE WHEN sqlc.arg(ascending)::bool THEN r.depart_at END ASC,
  CASE WHEN NOT sqlc.arg(ascending)::bool THEN r.depart_at END DESC,
  b.id DESC
LIMIT 200;

-- name: ListRideBookingIDs :many
SELECT id FROM bookings WHERE ride_id = $1 ORDER BY created_at DESC, id DESC LIMIT 200;

-- name: GetBookingViews :many
SELECT
  b.id, b.ride_id, b.passenger_id, b.seats, b.seat_price_paise, b.fee_total_paise, b.currency, b.status,
  b.hold_expires_at, b.approval_expires_at, b.cancelled_by, b.cancel_reason, b.paid_at, b.confirmed_at, b.closed_at, b.created_at,
  r.driver_id, r.vehicle_make, r.vehicle_model, r.vehicle_color, r.vehicle_plate,
  r.origin_name, ST_Y(r.origin_point::geometry)::float8 AS origin_lat, ST_X(r.origin_point::geometry)::float8 AS origin_lng,
  r.dest_name, ST_Y(r.dest_point::geometry)::float8 AS dest_lat, ST_X(r.dest_point::geometry)::float8 AS dest_lng,
  r.depart_at, r.duration_s, r.seats_total, r.seats_left, r.price_paise, r.fee_paise, r.currency AS ride_currency,
  r.booking_mode, r.status AS ride_status, r.completed_at AS ride_completed_at, r.heading_at AS ride_heading_at,
  -- Pickup/drop lat/lng are 0 when the point is null (phase 1 rides); pickup_name tells them apart.
  r.pickup_name, r.pickup_address, COALESCE(ST_Y(r.pickup_point::geometry), 0)::float8 AS pickup_lat,
  COALESCE(ST_X(r.pickup_point::geometry), 0)::float8 AS pickup_lng, r.pickup_note,
  r.drop_name, r.drop_address, COALESCE(ST_Y(r.drop_point::geometry), 0)::float8 AS drop_lat,
  COALESCE(ST_X(r.drop_point::geometry), 0)::float8 AS drop_lng, r.drop_note,
  d.name AS driver_name, d.photo_key AS driver_photo_key, d.rating_avg AS driver_rating_avg, d.rating_count AS driver_rating_count,
  p.name AS passenger_name, p.photo_key AS passenger_photo_key, p.rating_avg AS passenger_rating_avg, p.rating_count AS passenger_rating_count,
  po.id AS order_id, po.gateway_order_id, po.amount_paise AS order_amount_paise, po.currency AS order_currency, po.status AS order_status,
  coalesce(rf.amount_paise, 0)::int AS refund_amount_paise, coalesce(rf.status::text, '')::text AS refund_status, coalesce(rf.reason::text, '')::text AS refund_reason,
  (mr.id IS NOT NULL)::bool AS caller_rated, mr.stars AS my_stars, mr.comment AS my_comment
FROM bookings b
JOIN rides r ON r.id = b.ride_id
JOIN users d ON d.id = r.driver_id
JOIN users p ON p.id = b.passenger_id
LEFT JOIN payment_orders po ON po.booking_id = b.id
LEFT JOIN LATERAL (
  SELECT x.amount_paise, x.status, x.reason FROM refunds x WHERE x.booking_id = b.id ORDER BY x.created_at DESC, x.id DESC LIMIT 1
) rf ON true
-- Only the caller's own rating: the other side's stays hidden until reveal.
LEFT JOIN ratings mr ON mr.booking_id = b.id AND mr.rater_id = sqlc.arg(caller_id)
WHERE b.id = ANY(sqlc.arg(ids)::uuid[]);

-- name: GetRideDriverForBooking :one
SELECT driver_id FROM rides WHERE id = $1;
