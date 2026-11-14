package search

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

type Repo interface {
	Search(ctx context.Context, p dbq.SearchRidesParams) ([]rides.SummaryRow, error)
}

type pgRepo struct{ q *dbq.Queries }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{dbq.New(pool)} }

func (r pgRepo) Search(ctx context.Context, p dbq.SearchRidesParams) ([]rides.SummaryRow, error) {
	rows, err := r.q.SearchRides(ctx, p)
	out := make([]rides.SummaryRow, len(rows))
	for i, row := range rows {
		out[i] = rides.SummaryRow(row)
	}
	return out, err
}
