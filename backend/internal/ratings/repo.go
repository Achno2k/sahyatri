package ratings

import (
	"context"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

type Repo interface {
	// Submit stores the rater's rating of the other side. It reveals both when this is the second one.
	Submit(ctx context.Context, raterID, bookingID uuid.UUID, stars int32, comment *string) (r dbq.Rating, revealed bool, err error)
	// RevealDue reveals the booking's ratings if the 7-day window has passed (reveal_ratings job).
	RevealDue(ctx context.Context, bookingID uuid.UUID) error
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (p pgRepo) Submit(ctx context.Context, raterID, bookingID uuid.UUID, stars int32, comment *string) (dbq.Rating, bool, error) {
	var out dbq.Rating
	var revealed bool
	err := db.Tx(ctx, p.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		b, err := q.LockRatingBooking(ctx, bookingID)
		if db.IsNoRows(err) || (err == nil && raterID != b.PassengerID && raterID != b.DriverID) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		if b.Status != dbq.BookingStatusCompleted || b.CompletedAt == nil || time.Since(*b.CompletedAt) > rateWindow {
			return errNotRateable
		}
		ratee := b.DriverID
		if raterID == b.DriverID {
			ratee = b.PassengerID
		}
		out, err = q.InsertRating(ctx, dbq.InsertRatingParams{
			ID: uuid.Must(uuid.NewV7()), BookingID: bookingID, RaterID: raterID, RateeID: ratee, Stars: stars, Comment: comment,
		})
		if db.IsUniqueViolation(err, "ratings_booking_id_rater_id_key") {
			return errAlreadyRated
		}
		if err != nil {
			return err
		}
		// The booking lock makes this count see the other side's rating if it committed first.
		n, err := q.CountBookingRatings(ctx, bookingID)
		if err != nil {
			return err
		}
		if n == 1 {
			return jobs.Enqueue(ctx, tx, KindRevealRatings, revealPayload{bookingID}, b.CompletedAt.Add(rateWindow))
		}
		revealed = true
		return reveal(ctx, q, b.PassengerID, b.DriverID, bookingID)
	})
	return out, revealed, err
}

// reveal sets revealed_at on the booking's ratings and recomputes each ratee's average,
// locking both users in ID order. Caller holds the booking lock.
func reveal(ctx context.Context, q *dbq.Queries, passengerID, driverID, bookingID uuid.UUID) error {
	ids := []uuid.UUID{passengerID, driverID}
	slices.SortFunc(ids, func(a, b uuid.UUID) int { return slices.Compare(a[:], b[:]) })
	if err := q.LockUsers(ctx, ids); err != nil {
		return err
	}
	ratees, err := q.RevealBookingRatings(ctx, bookingID)
	if err != nil {
		return err
	}
	for _, id := range ratees {
		if err := q.RecomputeUserRating(ctx, id); err != nil {
			return err
		}
	}
	return nil
}

func (p pgRepo) RevealDue(ctx context.Context, bookingID uuid.UUID) error {
	return db.Tx(ctx, p.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		b, err := q.LockRatingBooking(ctx, bookingID)
		if db.IsNoRows(err) {
			return nil
		}
		if err != nil {
			return err
		}
		if b.CompletedAt == nil {
			return nil
		}
		if due := b.CompletedAt.Add(rateWindow); time.Now().Before(due) {
			return jobs.Enqueue(ctx, tx, KindRevealRatings, revealPayload{bookingID}, due) // ran early; try again when due
		}
		return reveal(ctx, q, b.PassengerID, b.DriverID, bookingID)
	})
}
