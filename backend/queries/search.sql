-- name: SearchRides :many
-- Select list matches RidesListByDriver (row types convert). Keyset on (depart_at, id).
SELECT r.id, r.driver_id, u.name AS driver_name, u.photo_key AS driver_photo_key,
  u.rating_avg AS driver_rating_avg, u.rating_count AS driver_rating_count,
  r.vehicle_make, r.vehicle_model, r.vehicle_color, r.vehicle_plate,
  r.origin_name, ST_Y(r.origin_point::geometry)::float8 AS origin_lat, ST_X(r.origin_point::geometry)::float8 AS origin_lng,
  r.dest_name, ST_Y(r.dest_point::geometry)::float8 AS dest_lat, ST_X(r.dest_point::geometry)::float8 AS dest_lng,
  r.depart_at, r.duration_s, r.seats_total, r.seats_left, r.price_paise, r.fee_paise, r.currency, r.booking_mode, r.status,
  r.heading_at
FROM rides r JOIN users u ON u.id = r.driver_id
WHERE r.status = 'scheduled'
  AND r.depart_at >= @day_start AND r.depart_at < @day_end AND r.depart_at > now()
  AND r.seats_left >= @seats
  AND ST_DWithin(r.origin_point, ST_SetSRID(ST_MakePoint(@from_lng::float8, @from_lat::float8), 4326)::geography, 15000)
  AND ST_DWithin(r.dest_point, ST_SetSRID(ST_MakePoint(@to_lng::float8, @to_lat::float8), 4326)::geography, 15000)
  AND (sqlc.narg(after_depart)::timestamptz IS NULL
       OR (r.depart_at, r.id) > (sqlc.narg(after_depart)::timestamptz, sqlc.narg(after_id)::uuid))
ORDER BY r.depart_at, r.id
LIMIT @lim;
