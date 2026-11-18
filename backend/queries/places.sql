-- name: PlacesInsertRouteQuote :exec
INSERT INTO route_quotes (id, user_id, from_point, to_point, distance_m, duration_s, polyline, summary, has_tolls, expires_at)
VALUES (
  @id, @user_id,
  ST_SetSRID(ST_MakePoint(@from_lng::float8, @from_lat::float8), 4326)::geography,
  ST_SetSRID(ST_MakePoint(@to_lng::float8, @to_lat::float8), 4326)::geography,
  @distance_m, @duration_s, @polyline, @summary, sqlc.narg(has_tolls), @expires_at
);

-- name: PlacesGetRouteQuote :one
SELECT id, user_id,
  ST_Y(from_point::geometry)::float8 AS from_lat, ST_X(from_point::geometry)::float8 AS from_lng,
  ST_Y(to_point::geometry)::float8 AS to_lat, ST_X(to_point::geometry)::float8 AS to_lng,
  distance_m, duration_s, polyline, summary, has_tolls, expires_at
FROM route_quotes WHERE id = $1;

-- name: PlacesDeleteExpiredRouteQuotes :exec
-- Opportunistic cleanup on each route request; served by the expires_at index.
DELETE FROM route_quotes WHERE expires_at < @before;
