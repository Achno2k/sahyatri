package rides

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

// JobCompleteRide marks a ride completed at depart_at + duration_s + 1 h. be-book owns its handler.
const JobCompleteRide = "complete_ride"

// Repo is ride storage. Tx gives a Repo bound to one transaction; lock methods need it.
type Repo interface {
	Tx(ctx context.Context, fn func(Repo) error) error
	LockVehicle(ctx context.Context, id uuid.UUID) (dbq.RidesLockVehicleRow, error)
	Insert(ctx context.Context, p dbq.RidesInsertParams, stops []Stop) error
	LockRide(ctx context.Context, id uuid.UUID) (dbq.RidesLockRow, error)
	Update(ctx context.Context, p dbq.RidesUpdateParams) error
	EnqueueComplete(ctx context.Context, rideID uuid.UUID, runAt time.Time) error
	HasLiveBookings(ctx context.Context, rideID uuid.UUID) (bool, error)
	GetSummary(ctx context.Context, id uuid.UUID) (SummaryRow, error)
	GetDetail(ctx context.Context, id uuid.UUID) (dbq.RidesGetDetailRow, error)
	ListStops(ctx context.Context, rideID uuid.UUID) ([]dbq.RidesListStopsRow, error)
	MyBooking(ctx context.Context, rideID, passengerID uuid.UUID) (*dbq.RidesMyBookingRow, error)
	ListByDriver(ctx context.Context, p dbq.RidesListByDriverParams) ([]SummaryRow, error)
	// BookingCounts returns pending_approval counts and confirmed seats; rides with neither are absent.
	BookingCounts(ctx context.Context, rideIDs []uuid.UUID) ([]dbq.RidesBookingCountsRow, error)
}

type pgRepo struct {
	pool *pgxpool.Pool
	tx   dbq.DBTX
	q    *dbq.Queries
}

func NewRepo(pool *pgxpool.Pool) Repo { return &pgRepo{pool: pool, tx: pool, q: dbq.New(pool)} }

// Onboarded is the onboarding gate lookup.
// shortcut: local query until be-auth's users.OnboardedFunc is merged; then use that.
func Onboarded(pool *pgxpool.Pool) authn.OnboardedFunc {
	q := dbq.New(pool)
	return func(ctx context.Context, userID uuid.UUID) (bool, error) { return q.RidesUserOnboarded(ctx, userID) }
}

func (r *pgRepo) Tx(ctx context.Context, fn func(Repo) error) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		return fn(&pgRepo{pool: r.pool, tx: tx, q: dbq.New(tx)})
	})
}

func (r *pgRepo) LockVehicle(ctx context.Context, id uuid.UUID) (dbq.RidesLockVehicleRow, error) {
	return r.q.RidesLockVehicle(ctx, id)
}

func (r *pgRepo) Insert(ctx context.Context, p dbq.RidesInsertParams, stops []Stop) error {
	if err := r.q.RidesInsert(ctx, p); err != nil {
		return err
	}
	for i, s := range stops {
		if err := r.q.RidesInsertStop(ctx, dbq.RidesInsertStopParams{
			ID: uuid.Must(uuid.NewV7()), RideID: p.ID, Seq: int32(i), Name: s.Name, Lat: s.Lat, Lng: s.Lng, ArriveAt: s.ArriveAt,
		}); err != nil {
			return err
		}
	}
	return nil
}

func (r *pgRepo) LockRide(ctx context.Context, id uuid.UUID) (dbq.RidesLockRow, error) {
	return r.q.RidesLock(ctx, id)
}

func (r *pgRepo) Update(ctx context.Context, p dbq.RidesUpdateParams) error {
	return r.q.RidesUpdate(ctx, p)
}

func (r *pgRepo) EnqueueComplete(ctx context.Context, rideID uuid.UUID, runAt time.Time) error {
	return jobs.Enqueue(ctx, r.tx, JobCompleteRide, map[string]uuid.UUID{"ride_id": rideID}, runAt)
}

func (r *pgRepo) HasLiveBookings(ctx context.Context, rideID uuid.UUID) (bool, error) {
	return r.q.RidesHasLiveBookings(ctx, rideID)
}

func (r *pgRepo) GetSummary(ctx context.Context, id uuid.UUID) (SummaryRow, error) {
	row, err := r.q.RidesGetSummary(ctx, id)
	return SummaryRow(row), err
}

func (r *pgRepo) GetDetail(ctx context.Context, id uuid.UUID) (dbq.RidesGetDetailRow, error) {
	return r.q.RidesGetDetail(ctx, id)
}

func (r *pgRepo) ListStops(ctx context.Context, rideID uuid.UUID) ([]dbq.RidesListStopsRow, error) {
	return r.q.RidesListStops(ctx, rideID)
}

func (r *pgRepo) MyBooking(ctx context.Context, rideID, passengerID uuid.UUID) (*dbq.RidesMyBookingRow, error) {
	b, err := r.q.RidesMyBooking(ctx, dbq.RidesMyBookingParams{RideID: rideID, PassengerID: passengerID})
	if db.IsNoRows(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &b, nil
}

func (r *pgRepo) ListByDriver(ctx context.Context, p dbq.RidesListByDriverParams) ([]SummaryRow, error) {
	return r.q.RidesListByDriver(ctx, p)
}

func (r *pgRepo) BookingCounts(ctx context.Context, rideIDs []uuid.UUID) ([]dbq.RidesBookingCountsRow, error) {
	return r.q.RidesBookingCounts(ctx, rideIDs)
}
