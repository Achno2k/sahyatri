package search

import (
	"context"
	"encoding/base64"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

// IST is India time; search dates are India days.
var IST = time.FixedZone("IST", 5*3600+1800)

type Service interface {
	Rides(ctx context.Context, userID uuid.UUID, q Query) (Page, error)
}

type service struct {
	repo      Repo
	photoBase string
}

func NewService(repo Repo, photoBase string) Service { return service{repo, photoBase} }

func (s service) Rides(ctx context.Context, userID uuid.UUID, q Query) (Page, error) {
	p := dbq.SearchRidesParams{
		DayStart: q.Date, DayEnd: q.Date.AddDate(0, 0, 1), Seats: int32(q.Seats),
		FromLat: q.From.Lat, FromLng: q.From.Lng, ToLat: q.To.Lat, ToLng: q.To.Lng,
		Lim: int32(q.Limit + 1), // one extra row tells us there is a next page
	}
	if q.Cursor != "" {
		at, id, err := decodeCursor(q.Cursor)
		if err != nil {
			return Page{}, httpx.Invalid("cursor", "invalid")
		}
		p.AfterDepart, p.AfterID = &at, &id
	}
	rows, err := s.repo.Search(ctx, p)
	if err != nil {
		return Page{}, err
	}
	page, now := Page{Items: []rides.Summary{}}, time.Now()
	if len(rows) > q.Limit {
		rows = rows[:q.Limit]
		c := encodeCursor(rows[len(rows)-1].DepartAt, rows[len(rows)-1].ID)
		page.NextCursor = &c
	}
	for _, r := range rows {
		page.Items = append(page.Items, rides.ToSummary(r, s.photoBase, r.DriverID == userID, now))
	}
	return page, nil
}

func encodeCursor(at time.Time, id uuid.UUID) string {
	return base64.RawURLEncoding.EncodeToString([]byte(at.UTC().Format(time.RFC3339Nano) + "," + id.String()))
}

func decodeCursor(c string) (time.Time, uuid.UUID, error) {
	b, err := base64.RawURLEncoding.DecodeString(c)
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	ts, idStr, _ := strings.Cut(string(b), ",")
	at, err := time.Parse(time.RFC3339Nano, ts)
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	id, err := uuid.Parse(idStr)
	return at, id, err
}
