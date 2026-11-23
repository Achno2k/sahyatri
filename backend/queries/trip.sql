-- name: TripLockRide :one
SELECT id, driver_id, status, depart_at, heading_at FROM rides WHERE id = $1 FOR UPDATE;

-- name: TripSetHeading :exec
UPDATE rides SET heading_at = @heading_at WHERE id = @id;

-- name: TripConfirmedPassengers :many
SELECT passenger_id FROM bookings WHERE ride_id = $1 AND status = 'confirmed' ORDER BY created_at, id;

-- name: TripLockLive :exec
-- Serializes location writes per ride or booking (latest point and trail stay consistent).
SELECT pg_advisory_xact_lock(hashtextextended('live:' || @id::text, 0));

-- name: TripGetRide :one
-- Pickup/drop lat/lng are 0 when the point is null (phase 1 rides); pickup_name tells them apart.
SELECT id, driver_id, status, depart_at, heading_at, started_at, completed_at,
  distance_m, duration_s, route_polyline,
  origin_name, ST_Y(origin_point::geometry)::float8 AS origin_lat, ST_X(origin_point::geometry)::float8 AS origin_lng,
  dest_name, ST_Y(dest_point::geometry)::float8 AS dest_lat, ST_X(dest_point::geometry)::float8 AS dest_lng,
  pickup_name, pickup_address, COALESCE(ST_Y(pickup_point::geometry), 0)::float8 AS pickup_lat,
  COALESCE(ST_X(pickup_point::geometry), 0)::float8 AS pickup_lng, pickup_note,
  drop_name, drop_address, COALESCE(ST_Y(drop_point::geometry), 0)::float8 AS drop_lat,
  COALESCE(ST_X(drop_point::geometry), 0)::float8 AS drop_lng, drop_note
FROM rides WHERE id = $1;

-- name: TripGetRideLive :one
SELECT ST_Y(point::geometry)::float8 AS lat, ST_X(point::geometry)::float8 AS lng,
  accuracy_m, speed_mps, heading_deg, recorded_at
FROM ride_live WHERE ride_id = $1;

-- name: TripUpsertRideLive :exec
INSERT INTO ride_live (ride_id, point, accuracy_m, speed_mps, heading_deg, recorded_at)
VALUES (@ride_id, ST_SetSRID(ST_MakePoint(@lng::float8, @lat::float8), 4326)::geography,
  sqlc.narg(accuracy_m)::real, sqlc.narg(speed_mps)::real, sqlc.narg(heading_deg)::real, @recorded_at)
ON CONFLICT (ride_id) DO UPDATE SET point = EXCLUDED.point, accuracy_m = EXCLUDED.accuracy_m,
  speed_mps = EXCLUDED.speed_mps, heading_deg = EXCLUDED.heading_deg, recorded_at = EXCLUDED.recorded_at
WHERE ride_live.recorded_at < EXCLUDED.recorded_at;

-- name: TripLastTrailAt :one
SELECT recorded_at FROM ride_trail WHERE ride_id = $1 ORDER BY recorded_at DESC LIMIT 1;

-- name: TripInsertTrail :exec
INSERT INTO ride_trail (ride_id, point, recorded_at)
VALUES (@ride_id, ST_SetSRID(ST_MakePoint(@lng::float8, @lat::float8), 4326)::geography, @recorded_at);

-- name: TripGetBooking :one
SELECT b.id, b.ride_id, b.passenger_id, b.status, r.driver_id, r.status AS ride_status, r.heading_at
FROM bookings b JOIN rides r ON r.id = b.ride_id WHERE b.id = $1;

-- name: TripUpsertBookingLive :execrows
INSERT INTO booking_live (booking_id, point, accuracy_m, speed_mps, heading_deg, recorded_at)
VALUES (@booking_id, ST_SetSRID(ST_MakePoint(@lng::float8, @lat::float8), 4326)::geography,
  sqlc.narg(accuracy_m)::real, sqlc.narg(speed_mps)::real, sqlc.narg(heading_deg)::real, @recorded_at)
ON CONFLICT (booking_id) DO UPDATE SET point = EXCLUDED.point, accuracy_m = EXCLUDED.accuracy_m,
  speed_mps = EXCLUDED.speed_mps, heading_deg = EXCLUDED.heading_deg, recorded_at = EXCLUDED.recorded_at
WHERE booking_live.recorded_at < EXCLUDED.recorded_at;

-- name: TripLivePassengers :many
-- Confirmed and completed bookings with each passenger's latest shared point (lat/lng 0 when has_point is false).
SELECT b.id AS booking_id, b.seats, u.id AS passenger_id, u.name AS passenger_name, u.photo_key AS passenger_photo_key,
  (l.booking_id IS NOT NULL)::bool AS has_point,
  COALESCE(ST_Y(l.point::geometry), 0)::float8 AS lat, COALESCE(ST_X(l.point::geometry), 0)::float8 AS lng,
  l.accuracy_m, l.speed_mps, l.heading_deg, l.recorded_at
FROM bookings b
JOIN users u ON u.id = b.passenger_id
LEFT JOIN booking_live l ON l.booking_id = b.id
WHERE b.ride_id = $1 AND b.status IN ('confirmed', 'completed')
ORDER BY b.created_at, b.id;

-- name: TripPurgeTrails :execrows
-- Trails of rides that ended (completed or cancelled) more than 24 h ago.
DELETE FROM ride_trail t USING rides r
WHERE t.ride_id = r.id AND r.status IN ('completed', 'cancelled')
  AND COALESCE(r.completed_at, r.cancelled_at, r.updated_at) < now() - interval '24 hours';

-- name: TripPurgeRideLive :execrows
DELETE FROM ride_live l USING rides r
WHERE l.ride_id = r.id AND r.status IN ('completed', 'cancelled')
  AND COALESCE(r.completed_at, r.cancelled_at, r.updated_at) < now() - interval '24 hours';

-- name: TripPurgeBookingLive :execrows
DELETE FROM booking_live l USING bookings b, rides r
WHERE l.booking_id = b.id AND b.ride_id = r.id AND r.status IN ('completed', 'cancelled')
  AND COALESCE(r.completed_at, r.cancelled_at, r.updated_at) < now() - interval '24 hours';

-- name: EnsurePurgeTrailsJob :exec
INSERT INTO jobs (id, kind, payload, run_at)
SELECT $1, 'purge_trails', '{}', now()
WHERE NOT EXISTS (SELECT 1 FROM jobs WHERE kind = 'purge_trails' AND done_at IS NULL);

-- name: TripSentMessage :one
-- A message the passenger already sent in their conversation for the ride (signal repeat lookup).
SELECT m.* FROM messages m JOIN conversations c ON c.id = m.conversation_id
WHERE c.ride_id = @ride_id AND c.passenger_id = @passenger_id AND m.sender_id = @passenger_id AND m.client_msg_id = @client_msg_id;
