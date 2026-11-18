package trip

import (
	"context"
	"sort"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/chat"
	"github.com/Achno2k/sahyatri/backend/internal/notifications"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

// HeadingResult is the outcome of POST /rides/{id}/heading.
type HeadingResult struct {
	Changed    bool        // false for a repeat call
	At         time.Time   // heading_at
	Passengers []uuid.UUID // confirmed passengers (pushed in the same transaction)
}

// Stored is the outcome of storing a batch of driver points.
type Stored struct {
	Accepted int
	Latest   *Point // the new latest point, nil when the batch did not move it
}

// Repo is the trip store. Missing rows are httpx.ErrNotFound.
type Repo interface {
	// Heading sets heading_at on the driver's scheduled ride and enqueues pushes to confirmed passengers.
	Heading(ctx context.Context, driverID, rideID uuid.UUID, now time.Time) (HeadingResult, error)
	Ride(ctx context.Context, rideID uuid.UUID) (dbq.TripGetRideRow, error)
	// RideLive is the driver's latest point, nil before the first post.
	RideLive(ctx context.Context, rideID uuid.UUID) (*Point, error)
	// StoreRidePoints drops stale points, thins the trail and moves the latest point.
	StoreRidePoints(ctx context.Context, rideID uuid.UUID, headingAt *time.Time, pts []Point) (Stored, error)
	ConfirmedPassengers(ctx context.Context, rideID uuid.UUID) ([]uuid.UUID, error)
	// MyBookingStatus is the status of the user's latest booking on the ride, or "" without one.
	MyBookingStatus(ctx context.Context, rideID, userID uuid.UUID) (dbq.BookingStatus, error)
	LivePassengers(ctx context.Context, rideID uuid.UUID) ([]dbq.TripLivePassengersRow, error)
	Booking(ctx context.Context, bookingID uuid.UUID) (dbq.TripGetBookingRow, error)
	// SentMessage is the passenger's earlier message with this client_msg_id in their conversation for the ride, or nil.
	SentMessage(ctx context.Context, rideID, passengerID uuid.UUID, clientMsgID string) (*chat.Message, error)
	// StoreBookingPoint keeps p as the booking's latest point. It reports false when a newer point is already stored.
	StoreBookingPoint(ctx context.Context, bookingID uuid.UUID, p Point) (bool, error)
	// Purge deletes trails and live points of rides that ended over 24 h ago and schedules the next run.
	Purge(ctx context.Context, next time.Time) error
	EnsurePurgeJob(ctx context.Context) error
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (r pgRepo) Heading(ctx context.Context, driverID, rideID uuid.UUID, now time.Time) (HeadingResult, error) {
	var out HeadingResult
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		ride, err := q.TripLockRide(ctx, rideID)
		if db.IsNoRows(err) || (err == nil && ride.DriverID != driverID) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		if ride.Status != dbq.RideStatusScheduled {
			return errInvalidState
		}
		if ride.HeadingAt != nil {
			out.At = ride.HeadingAt.UTC()
			return nil // repeat: unchanged
		}
		if now.Before(ride.DepartAt.Add(-headingWindow)) {
			return errTooEarly
		}
		out.Changed, out.At = true, now.UTC()
		if err := q.TripSetHeading(ctx, dbq.TripSetHeadingParams{ID: rideID, HeadingAt: &out.At}); err != nil {
			return err
		}
		if out.Passengers, err = q.TripConfirmedPassengers(ctx, rideID); err != nil {
			return err
		}
		for _, p := range out.Passengers {
			if err := notifications.Enqueue(ctx, tx, notifications.Push{UserID: p, Title: "Your driver is on the way",
				Body: "Your driver is heading to the pickup point.",
				Data: map[string]string{"type": "ride_trip", "ride_id": rideID.String(), "trip_phase": rides.PhaseHeading}}); err != nil {
				return err
			}
		}
		return nil
	})
	return out, err
}

func (r pgRepo) Ride(ctx context.Context, rideID uuid.UUID) (dbq.TripGetRideRow, error) {
	row, err := dbq.New(r.pool).TripGetRide(ctx, rideID)
	if db.IsNoRows(err) {
		return row, httpx.ErrNotFound
	}
	return row, err
}

func (r pgRepo) RideLive(ctx context.Context, rideID uuid.UUID) (*Point, error) {
	return rideLive(ctx, dbq.New(r.pool), rideID)
}

func rideLive(ctx context.Context, q *dbq.Queries, rideID uuid.UUID) (*Point, error) {
	l, err := q.TripGetRideLive(ctx, rideID)
	if db.IsNoRows(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &Point{Lat: l.Lat, Lng: l.Lng, AccuracyM: l.AccuracyM, SpeedMps: l.SpeedMps, HeadingDeg: l.HeadingDeg, RecordedAt: l.RecordedAt.UTC()}, nil
}

func (r pgRepo) StoreRidePoints(ctx context.Context, rideID uuid.UUID, headingAt *time.Time, pts []Point) (Stored, error) {
	var out Stored
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		if err := q.TripLockLive(ctx, rideID.String()); err != nil {
			return err
		}
		latest, err := rideLive(ctx, q, rideID)
		if err != nil {
			return err
		}
		kept := keepPoints(pts, headingAt, latest)
		out.Accepted = len(kept)
		if len(kept) == 0 {
			return nil
		}
		last, err := q.TripLastTrailAt(ctx, rideID)
		hasLast := err == nil
		if err != nil && !db.IsNoRows(err) {
			return err
		}
		for _, p := range kept {
			if hasLast && p.RecordedAt.Before(last.Add(trailEvery)) {
				continue
			}
			if err := q.TripInsertTrail(ctx, dbq.TripInsertTrailParams{RideID: rideID, Lat: p.Lat, Lng: p.Lng, RecordedAt: p.RecordedAt}); err != nil {
				return err
			}
			last, hasLast = p.RecordedAt, true
		}
		newest := kept[len(kept)-1]
		if latest != nil && !newest.RecordedAt.After(latest.RecordedAt) {
			return nil
		}
		out.Latest = &newest
		return q.TripUpsertRideLive(ctx, dbq.TripUpsertRideLiveParams{RideID: rideID, Lat: newest.Lat, Lng: newest.Lng,
			AccuracyM: newest.AccuracyM, SpeedMps: newest.SpeedMps, HeadingDeg: newest.HeadingDeg, RecordedAt: newest.RecordedAt})
	})
	return out, err
}

// keepPoints drops points recorded before heading_at (less clock skew) or more than 10 min before the latest stored point,
// and sorts the rest by recorded_at.
func keepPoints(pts []Point, headingAt *time.Time, latest *Point) []Point {
	kept := make([]Point, 0, len(pts))
	for _, p := range pts {
		if beforeHeading(p.RecordedAt, headingAt) {
			continue
		}
		if latest != nil && p.RecordedAt.Before(latest.RecordedAt.Add(-staleAfter)) {
			continue
		}
		kept = append(kept, p)
	}
	sort.SliceStable(kept, func(i, j int) bool { return kept[i].RecordedAt.Before(kept[j].RecordedAt) })
	return kept
}

func (r pgRepo) ConfirmedPassengers(ctx context.Context, rideID uuid.UUID) ([]uuid.UUID, error) {
	return dbq.New(r.pool).TripConfirmedPassengers(ctx, rideID)
}

func (r pgRepo) MyBookingStatus(ctx context.Context, rideID, userID uuid.UUID) (dbq.BookingStatus, error) {
	b, err := dbq.New(r.pool).RidesMyBooking(ctx, dbq.RidesMyBookingParams{RideID: rideID, PassengerID: userID})
	if db.IsNoRows(err) {
		return "", nil
	}
	return b.Status, err
}

func (r pgRepo) LivePassengers(ctx context.Context, rideID uuid.UUID) ([]dbq.TripLivePassengersRow, error) {
	return dbq.New(r.pool).TripLivePassengers(ctx, rideID)
}

func (r pgRepo) SentMessage(ctx context.Context, rideID, passengerID uuid.UUID, clientMsgID string) (*chat.Message, error) {
	m, err := dbq.New(r.pool).TripSentMessage(ctx, dbq.TripSentMessageParams{RideID: rideID, PassengerID: passengerID, ClientMsgID: clientMsgID})
	if db.IsNoRows(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &chat.Message{ID: m.ID, ConversationID: m.ConversationID, Seq: m.Seq, SenderID: m.SenderID,
		ClientMsgID: m.ClientMsgID, Body: m.Body, CreatedAt: m.CreatedAt.UTC()}, nil
}

func (r pgRepo) Booking(ctx context.Context, bookingID uuid.UUID) (dbq.TripGetBookingRow, error) {
	b, err := dbq.New(r.pool).TripGetBooking(ctx, bookingID)
	if db.IsNoRows(err) {
		return b, httpx.ErrNotFound
	}
	return b, err
}

func (r pgRepo) StoreBookingPoint(ctx context.Context, bookingID uuid.UUID, p Point) (bool, error) {
	n, err := dbq.New(r.pool).TripUpsertBookingLive(ctx, dbq.TripUpsertBookingLiveParams{BookingID: bookingID, Lat: p.Lat, Lng: p.Lng,
		AccuracyM: p.AccuracyM, SpeedMps: p.SpeedMps, HeadingDeg: p.HeadingDeg, RecordedAt: p.RecordedAt})
	return n > 0, err
}

func (r pgRepo) Purge(ctx context.Context, next time.Time) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		if _, err := q.TripPurgeTrails(ctx); err != nil {
			return err
		}
		if _, err := q.TripPurgeRideLive(ctx); err != nil {
			return err
		}
		if _, err := q.TripPurgeBookingLive(ctx); err != nil {
			return err
		}
		return jobs.Enqueue(ctx, tx, JobPurgeTrails, struct{}{}, next)
	})
}

func (r pgRepo) EnsurePurgeJob(ctx context.Context) error {
	return dbq.New(r.pool).EnsurePurgeTrailsJob(ctx, uuid.Must(uuid.NewV7()))
}
