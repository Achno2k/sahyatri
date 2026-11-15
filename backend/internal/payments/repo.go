package payments

import (
	"context"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

// Repo gives the service transactions and plain reads.
type Repo interface {
	Tx(ctx context.Context, fn func(q *dbq.Queries) error) error
	Q() *dbq.Queries
	DB() dbq.DBTX
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (r pgRepo) Tx(ctx context.Context, fn func(q *dbq.Queries) error) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error { return fn(dbq.New(tx)) })
}

func (r pgRepo) Q() *dbq.Queries { return dbq.New(r.pool) }

func (r pgRepo) DB() dbq.DBTX { return r.pool }

// DevOrderAmount is the order lookup the Dev gateway needs.
func DevOrderAmount(pool *pgxpool.Pool) func(ctx context.Context, gatewayOrderID string) (int, error) {
	q := dbq.New(pool)
	return func(ctx context.Context, gatewayOrderID string) (int, error) {
		a, err := q.GetOrderAmountByGatewayID(ctx, &gatewayOrderID)
		if db.IsNoRows(err) {
			return 0, ErrNotFound
		}
		return int(a), err
	}
}
