package users

import (
	"context"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Repo is the users store. Get and Patch return httpx.ErrNotFound for missing or deleted users.
type Repo interface {
	Get(ctx context.Context, id uuid.UUID) (dbq.User, error)
	Patch(ctx context.Context, p dbq.PatchUserParams) (dbq.User, error)
	SetPhotoKey(ctx context.Context, id uuid.UUID, key string) error
	SetFcmToken(ctx context.Context, userID, sessionID uuid.UUID, token string) error
	ListRatings(ctx context.Context, p dbq.ListRatingsReceivedParams) ([]dbq.ListRatingsReceivedRow, error)
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func notFound(err error) error {
	if db.IsNoRows(err) {
		return httpx.ErrNotFound
	}
	return err
}

func (r pgRepo) Get(ctx context.Context, id uuid.UUID) (dbq.User, error) {
	u, err := dbq.New(r.pool).GetUser(ctx, id)
	return u, notFound(err)
}

func (r pgRepo) Patch(ctx context.Context, p dbq.PatchUserParams) (dbq.User, error) {
	u, err := dbq.New(r.pool).PatchUser(ctx, p)
	return u, notFound(err)
}

func (r pgRepo) SetPhotoKey(ctx context.Context, id uuid.UUID, key string) error {
	return dbq.New(r.pool).SetPhotoKey(ctx, dbq.SetPhotoKeyParams{ID: id, PhotoKey: &key})
}

func (r pgRepo) SetFcmToken(ctx context.Context, userID, sessionID uuid.UUID, token string) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		if err := q.ClearFcmToken(ctx, dbq.ClearFcmTokenParams{FcmToken: &token, SessionID: sessionID}); err != nil {
			return err
		}
		return q.SetFcmToken(ctx, dbq.SetFcmTokenParams{ID: sessionID, UserID: userID, FcmToken: &token})
	})
}

func (r pgRepo) ListRatings(ctx context.Context, p dbq.ListRatingsReceivedParams) ([]dbq.ListRatingsReceivedRow, error) {
	return dbq.New(r.pool).ListRatingsReceived(ctx, p)
}

// OnboardedFunc is the onboarding lookup for authn.RequireOnboarded.
func OnboardedFunc(pool *pgxpool.Pool) authn.OnboardedFunc {
	return func(ctx context.Context, userID uuid.UUID) (bool, error) {
		ok, err := dbq.New(pool).IsOnboarded(ctx, userID)
		if db.IsNoRows(err) {
			return false, nil
		}
		return ok, err
	}
}
