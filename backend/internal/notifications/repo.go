package notifications

import (
	"context"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

type Repo interface {
	// Tokens returns the FCM tokens of the user's live sessions.
	Tokens(ctx context.Context, userID uuid.UUID) ([]string, error)
}

type pgRepo struct{ q *dbq.Queries }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{dbq.New(pool)} }

func (r pgRepo) Tokens(ctx context.Context, userID uuid.UUID) ([]string, error) {
	return r.q.ListPushTokens(ctx, userID)
}
