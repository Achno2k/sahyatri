package vehicles

import (
	"context"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Repo is the vehicles store. Every write is scoped to the owner; a miss is httpx.ErrNotFound.
type Repo interface {
	List(ctx context.Context, ownerID uuid.UUID) ([]dbq.Vehicle, error)
	Create(ctx context.Context, p dbq.CreateVehicleParams) (dbq.Vehicle, error)
	Patch(ctx context.Context, p dbq.PatchVehicleParams) (dbq.Vehicle, error)
	Delete(ctx context.Context, id, ownerID uuid.UUID) error
}

type pgRepo struct{ q *dbq.Queries }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{dbq.New(pool)} }

func (r pgRepo) List(ctx context.Context, ownerID uuid.UUID) ([]dbq.Vehicle, error) {
	return r.q.ListVehicles(ctx, ownerID)
}

func (r pgRepo) Create(ctx context.Context, p dbq.CreateVehicleParams) (dbq.Vehicle, error) {
	return r.q.CreateVehicle(ctx, p)
}

func (r pgRepo) Patch(ctx context.Context, p dbq.PatchVehicleParams) (dbq.Vehicle, error) {
	v, err := r.q.PatchVehicle(ctx, p)
	if db.IsNoRows(err) {
		return v, httpx.ErrNotFound
	}
	return v, err
}

func (r pgRepo) Delete(ctx context.Context, id, ownerID uuid.UUID) error {
	n, err := r.q.DeleteVehicle(ctx, dbq.DeleteVehicleParams{ID: id, OwnerID: ownerID})
	if err == nil && n == 0 {
		return httpx.ErrNotFound
	}
	return err
}
