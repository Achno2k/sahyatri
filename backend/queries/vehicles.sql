-- name: ListVehicles :many
SELECT * FROM vehicles WHERE owner_id = $1 AND deleted_at IS NULL ORDER BY created_at, id;

-- name: CreateVehicle :one
INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats)
VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING *;

-- name: PatchVehicle :one
UPDATE vehicles SET
  make            = COALESCE(sqlc.narg(make), make),
  model           = COALESCE(sqlc.narg(model), model),
  color           = COALESCE(sqlc.narg(color), color),
  plate           = COALESCE(sqlc.narg(plate), plate),
  passenger_seats = COALESCE(sqlc.narg(passenger_seats), passenger_seats)
WHERE id = @id AND owner_id = @owner_id AND deleted_at IS NULL
RETURNING *;

-- name: DeleteVehicle :execrows
UPDATE vehicles SET deleted_at = now() WHERE id = $1 AND owner_id = $2 AND deleted_at IS NULL;
