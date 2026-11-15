package users

import (
	"context"
	"encoding/base64"
	"errors"
	"log/slog"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Service interface {
	Me(ctx context.Context, userID uuid.UUID) (Me, error)
	PatchMe(ctx context.Context, userID uuid.UUID, p MePatch) (Me, error)
	Public(ctx context.Context, id uuid.UUID) (PublicUser, error)
	PhotoURL(ctx context.Context, userID uuid.UUID, req PhotoURLRequest) (PhotoUpload, error)
	SetFcmToken(ctx context.Context, userID, sessionID uuid.UUID, token string) error
	Ratings(ctx context.Context, userID uuid.UUID, cursor string, limit int) (RatingsPage, error)
}

// Presigner makes a presigned PUT for an object key. The returned headers must be sent as is.
type Presigner interface {
	PresignPut(ctx context.Context, key, contentType string, size int64) (url string, headers map[string]string, expiresAt time.Time, err error)
}

type service struct {
	repo   Repo
	photos Photos
	signer Presigner
}

func NewService(repo Repo, photos Photos, signer Presigner) Service {
	return &service{repo: repo, photos: photos, signer: signer}
}

// meErr: the caller's own user is gone (deleted), so the session is no longer valid.
func meErr(err error) error {
	if errors.Is(err, httpx.ErrNotFound) {
		return httpx.ErrUnauthorized
	}
	return err
}

func (s *service) Me(ctx context.Context, userID uuid.UUID) (Me, error) {
	u, err := s.repo.Get(ctx, userID)
	if err != nil {
		return Me{}, meErr(err)
	}
	return s.photos.ToMe(u), nil
}

func (s *service) PatchMe(ctx context.Context, userID uuid.UUID, p MePatch) (Me, error) {
	arg := dbq.PatchUserParams{
		ID: userID, Name: p.Name.Ptr(),
		SetEmail: p.Email.Set, Email: p.Email.Ptr(),
		SetDob: p.Dob.Set, Dob: p.dob,
		SetBio: p.Bio.Set, Bio: p.Bio.Ptr(),
	}
	if p.Gender.Set {
		arg.Gender = dbq.NullGender{Gender: dbq.Gender(p.Gender.V), Valid: true}
	}
	u, err := s.repo.Patch(ctx, arg)
	if err != nil {
		return Me{}, meErr(err)
	}
	return s.photos.ToMe(u), nil
}

func (s *service) Public(ctx context.Context, id uuid.UUID) (PublicUser, error) {
	u, err := s.repo.Get(ctx, id)
	if err != nil {
		return PublicUser{}, err
	}
	return s.photos.toPublic(u), nil
}

func (s *service) PhotoURL(ctx context.Context, userID uuid.UUID, req PhotoURLRequest) (PhotoUpload, error) {
	key := "users/" + userID.String() + "/" + uuid.Must(uuid.NewV7()).String() + "." + photoExt[req.ContentType]
	url, headers, exp, err := s.signer.PresignPut(ctx, key, req.ContentType, req.SizeBytes)
	if err != nil {
		return PhotoUpload{}, err
	}
	if err := s.repo.SetPhotoKey(ctx, userID, key); err != nil {
		return PhotoUpload{}, err
	}
	return PhotoUpload{UploadURL: url, Method: "PUT", Headers: headers, PhotoURL: *s.photos.URL(&key), ExpiresAt: exp.UTC()}, nil
}

func (s *service) SetFcmToken(ctx context.Context, userID, sessionID uuid.UUID, token string) error {
	return s.repo.SetFcmToken(ctx, userID, sessionID, token)
}

func (s *service) Ratings(ctx context.Context, userID uuid.UUID, cursor string, limit int) (RatingsPage, error) {
	arg := dbq.ListRatingsReceivedParams{RateeID: userID, Lim: int32(limit) + 1}
	if cursor != "" {
		at, id, ok := decodeCursor(cursor)
		if !ok {
			return RatingsPage{}, httpx.Invalid("cursor", "invalid")
		}
		arg.HasCursor, arg.CursorAt, arg.CursorID = true, at, id
	}
	if _, err := s.repo.Get(ctx, userID); err != nil {
		return RatingsPage{}, err
	}
	rows, err := s.repo.ListRatings(ctx, arg)
	if err != nil {
		return RatingsPage{}, err
	}
	page := RatingsPage{Items: []RatingReceived{}}
	if len(rows) > limit {
		rows = rows[:limit]
		last := rows[limit-1]
		c := encodeCursor(last.CreatedAt, last.ID)
		page.NextCursor = &c
	}
	for _, r := range rows {
		page.Items = append(page.Items, RatingReceived{
			ID: r.ID, Stars: r.Stars, Comment: r.Comment, CreatedAt: r.CreatedAt.UTC(),
			Rater: UserSummary{ID: r.RaterID, Name: r.RaterName, PhotoURL: s.photos.URL(r.RaterPhotoKey)},
		})
	}
	return page, nil
}

func encodeCursor(at time.Time, id uuid.UUID) string {
	return base64.RawURLEncoding.EncodeToString([]byte(at.UTC().Format(time.RFC3339Nano) + "|" + id.String()))
}

func decodeCursor(c string) (time.Time, uuid.UUID, bool) {
	b, err := base64.RawURLEncoding.DecodeString(c)
	if err != nil {
		return time.Time{}, uuid.Nil, false
	}
	ts, ids, ok := strings.Cut(string(b), "|")
	at, err1 := time.Parse(time.RFC3339Nano, ts)
	id, err2 := uuid.Parse(ids)
	return at, id, ok && err1 == nil && err2 == nil
}

// DevPresigner is used when S3_BUCKET is empty: it logs and returns a placeholder URL.
type DevPresigner struct{ Log *slog.Logger }

func (d DevPresigner) PresignPut(ctx context.Context, key, contentType string, size int64) (string, map[string]string, time.Time, error) {
	d.Log.Info("dev presign (no upload happens)", slog.String("key", key))
	return "http://localhost/dev-upload/" + key, map[string]string{"Content-Type": contentType}, time.Now().Add(15 * time.Minute), nil
}
