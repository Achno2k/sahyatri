package bookings

import (
	"context"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

// Repo gives the service transactions and plain reads. Every booking transition runs inside Tx.
type Repo interface {
	Tx(ctx context.Context, fn func(tx pgx.Tx, q *dbq.Queries) error) error
	Q() *dbq.Queries
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (r pgRepo) Tx(ctx context.Context, fn func(tx pgx.Tx, q *dbq.Queries) error) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error { return fn(tx, dbq.New(tx)) })
}

func (r pgRepo) Q() *dbq.Queries { return dbq.New(r.pool) }
