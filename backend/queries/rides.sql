-- name: RidesUserOnboarded :one
-- shortcut: local onboarding lookup; switch to users.OnboardedFunc once be-auth lands.
SELECT EXISTS (SELECT 1 FROM users WHERE id = $1 AND onboarded_at IS NOT NULL AND deleted_at IS NULL);

-- name: RidesLockVehicle :one
SELECT id, owner_id, make, model, color, plate, passenger_seats, deleted_at
FROM vehicles WHERE id = $1 FOR UPDATE;

-- name: RidesInsert :exec
INSERT INTO rides (
  id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
  origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
  route_summary, route_has_tolls,
  pickup_name, pickup_address, pickup_point, pickup_note, drop_name, drop_address, drop_point, drop_note,
  seats_total, seats_left, price_paise, fee_paise, booking_mode, note
) VALUES (
  @id, @driver_id, @vehicle_id, @vehicle_make, @vehicle_model, @vehicle_color, @vehicle_plate,
  @origin_name, ST_SetSRID(ST_MakePoint(@origin_lng::float8, @origin_lat::float8), 4326)::geography,
  @dest_name, ST_SetSRID(ST_MakePoint(@dest_lng::float8, @dest_lat::float8), 4326)::geography,
  @depart_at, @distance_m, @duration_s, @route_polyline,
  @route_summary::text, sqlc.narg(route_has_tolls)::boolean,
  @pickup_name::text, @pickup_address::text,
  ST_SetSRID(ST_MakePoint(@pickup_lng::float8, @pickup_lat::float8), 4326)::geography, sqlc.narg(pickup_note)::text,
  @drop_name::text, @drop_address::text,
  ST_SetSRID(ST_MakePoint(@drop_lng::float8, @drop_lat::float8), 4326)::geography, sqlc.narg(drop_note)::text,
  @seats_total, @seats_total, @price_paise, @fee_paise, @booking_mode, @note
);

-- name: RidesInsertStop :exec
INSERT INTO ride_stops (id, ride_id, seq, name, point, arrive_at)
VALUES (@id, @ride_id, @seq, @name, ST_SetSRID(ST_MakePoint(@lng::float8, @lat::float8), 4326)::geography, @arrive_at);

-- name: RidesLock :one
SELECT id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
  depart_at, duration_s, seats_total, seats_left, price_paise, booking_mode, status, note
FROM rides WHERE id = $1 FOR UPDATE;

-- name: RidesUpdate :exec
UPDATE rides SET
  vehicle_id = @vehicle_id, vehicle_make = @vehicle_make, vehicle_model = @vehicle_model,
  vehicle_color = @vehicle_color, vehicle_plate = @vehicle_plate,
  depart_at = @depart_at, seats_total = @seats_total, seats_left = @seats_left,
  price_paise = @price_paise, booking_mode = @booking_mode, note = @note
WHERE id = @id;

-- name: RidesHasLiveBookings :one
SELECT EXISTS (
  SELECT 1 FROM bookings WHERE ride_id = $1 AND status IN ('awaiting_payment', 'pending_approval', 'confirmed')
);

-- name: RidesMyBooking :one
SELECT id, status, seats FROM bookings
WHERE ride_id = @ride_id AND passenger_id = @passenger_id
ORDER BY created_at DESC, id DESC LIMIT 1;

-- name: RidesGetSummary :one
-- Same select list as RidesListByDriver and SearchRides, so their row types convert to each other.
SELECT r.id, r.driver_id, u.name AS driver_name, u.photo_key AS driver_photo_key,
  u.rating_avg AS driver_rating_avg, u.rating_count AS driver_rating_count,
  r.vehicle_make, r.vehicle_model, r.vehicle_color, r.vehicle_plate,
  r.origin_name, ST_Y(r.origin_point::geometry)::float8 AS origin_lat, ST_X(r.origin_point::geometry)::float8 AS origin_lng,
  r.dest_name, ST_Y(r.dest_point::geometry)::float8 AS dest_lat, ST_X(r.dest_point::geometry)::float8 AS dest_lng,
  r.depart_at, r.duration_s, r.seats_total, r.seats_left, r.price_paise, r.fee_paise, r.currency, r.booking_mode, r.status,
  r.heading_at
FROM rides r JOIN users u ON u.id = r.driver_id
WHERE r.id = $1;

-- name: RidesGetDetail :one
-- Pickup/drop lat/lng are 0 when the point is null (phase 1 rides); pickup_name tells them apart.
SELECT distance_m, route_polyline, route_summary, route_has_tolls,
  pickup_name, pickup_address, COALESCE(ST_Y(pickup_point::geometry), 0)::float8 AS pickup_lat,
  COALESCE(ST_X(pickup_point::geometry), 0)::float8 AS pickup_lng, pickup_note,
  drop_name, drop_address, COALESCE(ST_Y(drop_point::geometry), 0)::float8 AS drop_lat,
  COALESCE(ST_X(drop_point::geometry), 0)::float8 AS drop_lng, drop_note,
  note, heading_at, started_at, cancelled_at, completed_at, created_at
FROM rides WHERE id = $1;

-- name: RidesListStops :many
SELECT name, ST_Y(point::geometry)::float8 AS lat, ST_X(point::geometry)::float8 AS lng, arrive_at
FROM ride_stops WHERE ride_id = $1 ORDER BY seq;

-- name: RidesListByDriver :many
-- shortcut: capped at 200 with no cursor (the API has none); add keyset paging if drivers exceed it.
SELECT r.id, r.driver_id, u.name AS driver_name, u.photo_key AS driver_photo_key,
  u.rating_avg AS driver_rating_avg, u.rating_count AS driver_rating_count,
  r.vehicle_make, r.vehicle_model, r.vehicle_color, r.vehicle_plate,
  r.origin_name, ST_Y(r.origin_point::geometry)::float8 AS origin_lat, ST_X(r.origin_point::geometry)::float8 AS origin_lng,
  r.dest_name, ST_Y(r.dest_point::geometry)::float8 AS dest_lat, ST_X(r.dest_point::geometry)::float8 AS dest_lng,
  r.depart_at, r.duration_s, r.seats_total, r.seats_left, r.price_paise, r.fee_paise, r.currency, r.booking_mode, r.status,
  r.heading_at
FROM rides r JOIN users u ON u.id = r.driver_id
WHERE r.driver_id = @driver_id AND r.status::text = ANY (@statuses::text[])
ORDER BY CASE WHEN @oldest_first::bool THEN r.depart_at END ASC, r.depart_at DESC, r.id
LIMIT 200;

-- name: RidesBookingCounts :many
-- Driver ride cards: one query for any number of rides, served by the (ride_id, status) index.
SELECT ride_id,
  count(*) FILTER (WHERE status = 'pending_approval')::int AS pending_requests,
  coalesce(sum(seats) FILTER (WHERE status = 'confirmed'), 0)::int AS confirmed_seats
FROM bookings
WHERE ride_id = ANY(@ride_ids::uuid[]) AND status IN ('pending_approval', 'confirmed')
GROUP BY ride_id;
