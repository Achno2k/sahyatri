package rides

import (
	"context"
	"net/http"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Service interface {
	Create(ctx context.Context, userID uuid.UUID, in CreateRequest) (Ride, error)
	Get(ctx context.Context, userID, rideID uuid.UUID) (Ride, error)
	Update(ctx context.Context, userID, rideID uuid.UUID, in PatchRequest) (Ride, error)
	ListMine(ctx context.Context, userID uuid.UUID, tab string) ([]Summary, error)
}

var (
	errRideLocked   = httpx.E(http.StatusConflict, "ride_locked", "This ride has bookings. Only the note can change.")
	errInvalidState = httpx.E(http.StatusConflict, "invalid_state", "This ride can no longer be edited.")
)

type service struct {
	repo      Repo
	places    places.Service
	photoBase string
	now       func() time.Time
}

func NewService(repo Repo, p places.Service, photoBase string) Service {
	return &service{repo: repo, places: p, photoBase: photoBase, now: time.Now}
}

// FeePaise is the per-seat platform fee by route distance.
func FeePaise(distanceM int) int {
	switch {
	case distanceM < 100_000:
		return 900
	case distanceM <= 300_000:
		return 1900
	default:
		return 2900
	}
}

// completeAt is when the complete_ride job is due.
func completeAt(departAt time.Time, durationS int32) time.Time {
	return departAt.Add(time.Duration(durationS)*time.Second + time.Hour)
}

func (s *service) Create(ctx context.Context, userID uuid.UUID, in CreateRequest) (Ride, error) {
	if !in.DepartAt.After(s.now()) {
		return Ride{}, httpx.Invalid("depart_at", "must be in the future")
	}
	origin, dest := in.Origin.point(), in.Destination.point()
	route, err := s.places.Route(ctx, places.LatLng{Lat: origin.Lat, Lng: origin.Lng}, places.LatLng{Lat: dest.Lat, Lng: dest.Lng})
	if err != nil {
		return Ride{}, err
	}
	id := uuid.Must(uuid.NewV7())
	err = s.repo.Tx(ctx, func(tx Repo) error {
		v, err := lockOwnVehicle(ctx, tx, in.VehicleID, userID, in.SeatsTotal)
		if err != nil {
			return err
		}
		p := dbq.RidesInsertParams{
			ID: id, DriverID: userID, VehicleID: v.ID,
			VehicleMake: v.Make, VehicleModel: v.Model, VehicleColor: v.Color, VehiclePlate: v.Plate,
			OriginName: origin.Name, OriginLat: origin.Lat, OriginLng: origin.Lng,
			DestName: dest.Name, DestLat: dest.Lat, DestLng: dest.Lng,
			DepartAt: in.DepartAt.UTC(), DistanceM: int32(route.DistanceM), DurationS: int32(route.DurationS),
			RoutePolyline: route.Polyline, SeatsTotal: int32(in.SeatsTotal), PricePaise: int32(*in.PricePaise),
			FeePaise: int32(FeePaise(route.DistanceM)), BookingMode: dbq.BookingMode(in.BookingMode), Note: in.Note,
		}
		stops := make([]Stop, len(in.Stops))
		for i, st := range in.Stops {
			pt := st.point()
			stops[i] = Stop{Name: pt.Name, Lat: pt.Lat, Lng: pt.Lng, ArriveAt: st.ArriveAt}
		}
		if err := tx.Insert(ctx, p, stops); err != nil {
			return err
		}
		return tx.EnqueueComplete(ctx, id, completeAt(p.DepartAt, p.DurationS))
	})
	if err != nil {
		return Ride{}, err
	}
	return s.Get(ctx, userID, id)
}

// lockOwnVehicle locks the vehicle row and checks owner, not deleted and seats (LLD ride edits).
func lockOwnVehicle(ctx context.Context, tx Repo, vehicleID, userID uuid.UUID, seats int) (dbq.RidesLockVehicleRow, error) {
	v, err := tx.LockVehicle(ctx, vehicleID)
	if db.IsNoRows(err) || err == nil && (v.OwnerID != userID || v.DeletedAt != nil) {
		return v, httpx.Invalid("vehicle_id", "not found")
	}
	if err != nil {
		return v, err
	}
	if seats > int(v.PassengerSeats) {
		return v, httpx.Invalid("seats_total", "more than the vehicle's passenger seats")
	}
	return v, nil
}

func (s *service) Get(ctx context.Context, userID, rideID uuid.UUID) (Ride, error) {
	sum, err := s.repo.GetSummary(ctx, rideID)
	if db.IsNoRows(err) {
		return Ride{}, httpx.ErrNotFound
	}
	if err != nil {
		return Ride{}, err
	}
	det, err := s.repo.GetDetail(ctx, rideID)
	if err != nil {
		return Ride{}, err
	}
	stops, err := s.repo.ListStops(ctx, rideID)
	if err != nil {
		return Ride{}, err
	}
	live, err := s.repo.HasLiveBookings(ctx, rideID)
	if err != nil {
		return Ride{}, err
	}
	mine, err := s.repo.MyBooking(ctx, rideID, userID)
	if err != nil {
		return Ride{}, err
	}
	isDriver := sum.DriverID == userID
	out := Ride{
		Summary:         ToSummary(sum, s.photoBase, isDriver || mine != nil && mine.Status == dbq.BookingStatusConfirmed, s.now()),
		DistanceM:       int(det.DistanceM),
		DurationS:       int(sum.DurationS),
		RoutePolyline:   det.RoutePolyline,
		Note:            det.Note,
		Stops:           make([]Stop, len(stops)),
		IsDriver:        isDriver,
		HasLiveBookings: live,
		CancelledAt:     utc(det.CancelledAt),
		CompletedAt:     utc(det.CompletedAt),
		CreatedAt:       det.CreatedAt.UTC(),
	}
	for i, st := range stops {
		out.Stops[i] = Stop{Name: st.Name, Lat: st.Lat, Lng: st.Lng, ArriveAt: utc(st.ArriveAt)}
	}
	if mine != nil {
		out.MyBooking = &BookingRef{ID: mine.ID, Status: string(mine.Status), Seats: int(mine.Seats)}
	}
	if isDriver {
		sums := []Summary{out.Summary}
		if err := s.addCounts(ctx, sums); err != nil {
			return Ride{}, err
		}
		out.Summary = sums[0]
	}
	return out, nil
}

// addCounts fills the driver-only booking counts of sums in one query.
func (s *service) addCounts(ctx context.Context, sums []Summary) error {
	ids := make([]uuid.UUID, len(sums))
	for i, x := range sums {
		ids[i] = x.ID
	}
	rows, err := s.repo.BookingCounts(ctx, ids)
	if err != nil {
		return err
	}
	byID := make(map[uuid.UUID]dbq.RidesBookingCountsRow, len(rows))
	for _, r := range rows {
		byID[r.RideID] = r
	}
	for i := range sums {
		c := byID[sums[i].ID]
		pending, seats := int(c.PendingRequests), int(c.ConfirmedSeats)
		sums[i].PendingRequests, sums[i].ConfirmedSeats = &pending, &seats
	}
	return nil
}

func (s *service) Update(ctx context.Context, userID, rideID uuid.UUID, in PatchRequest) (Ride, error) {
	err := s.repo.Tx(ctx, func(tx Repo) error {
		cur, err := tx.LockRide(ctx, rideID)
		if db.IsNoRows(err) || err == nil && cur.DriverID != userID {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		if cur.Status == dbq.RideStatusCancelled || cur.Status == dbq.RideStatusCompleted {
			return errInvalidState
		}
		p := dbq.RidesUpdateParams{
			ID: rideID, VehicleID: cur.VehicleID, VehicleMake: cur.VehicleMake, VehicleModel: cur.VehicleModel,
			VehicleColor: cur.VehicleColor, VehiclePlate: cur.VehiclePlate, DepartAt: cur.DepartAt,
			SeatsTotal: cur.SeatsTotal, SeatsLeft: cur.SeatsLeft, PricePaise: cur.PricePaise,
			BookingMode: cur.BookingMode, Note: cur.Note,
		}
		if in.Note.Set {
			p.Note = in.Note.Ptr()
		}
		if in.locked() {
			if cur.Status != dbq.RideStatusScheduled {
				return errInvalidState
			}
			live, err := tx.HasLiveBookings(ctx, rideID)
			if err != nil {
				return err
			}
			if live {
				return errRideLocked
			}
			if in.DepartAt.Set {
				if !in.DepartAt.V.After(s.now()) {
					return httpx.Invalid("depart_at", "must be in the future")
				}
				p.DepartAt = in.DepartAt.V.UTC()
			}
			if in.PricePaise.Set {
				p.PricePaise = int32(in.PricePaise.V)
			}
			if in.BookingMode.Set {
				p.BookingMode = dbq.BookingMode(in.BookingMode.V)
			}
			if in.SeatsTotal.Set {
				p.SeatsTotal = int32(in.SeatsTotal.V)
				p.SeatsLeft = p.SeatsTotal - (cur.SeatsTotal - cur.SeatsLeft) // keeps held+confirmed (0 here)
			}
			if in.VehicleID.Set {
				p.VehicleID = in.VehicleID.V
			}
			// Every locked-field edit re-checks the resulting vehicle and seats under the vehicle lock (LLD).
			v, err := lockOwnVehicle(ctx, tx, p.VehicleID, userID, int(p.SeatsTotal))
			if err != nil {
				return err
			}
			if in.VehicleID.Set { // re-snapshot only on a vehicle change
				p.VehicleMake, p.VehicleModel, p.VehicleColor, p.VehiclePlate = v.Make, v.Model, v.Color, v.Plate
			}
			// The old job stays queued; its handler checks the current due time and reschedules or no-ops.
			if !p.DepartAt.Equal(cur.DepartAt) {
				if err := tx.EnqueueComplete(ctx, rideID, completeAt(p.DepartAt, cur.DurationS)); err != nil {
					return err
				}
			}
		}
		return tx.Update(ctx, p)
	})
	if err != nil {
		return Ride{}, err
	}
	return s.Get(ctx, userID, rideID)
}

// utc keeps API timestamps in UTC whatever the DB session time zone is.
func utc(t *time.Time) *time.Time {
	if t == nil {
		return nil
	}
	u := t.UTC()
	return &u
}

var tabs = map[string]dbq.RidesListByDriverParams{
	"upcoming":  {Statuses: []string{"scheduled", "in_progress"}, OldestFirst: true},
	"past":      {Statuses: []string{"completed"}},
	"cancelled": {Statuses: []string{"cancelled"}},
}

func (s *service) ListMine(ctx context.Context, userID uuid.UUID, tab string) ([]Summary, error) {
	p, ok := tabs[tab]
	if !ok {
		return nil, httpx.Invalid("tab", "must be upcoming, past or cancelled")
	}
	p.DriverID = userID
	rows, err := s.repo.ListByDriver(ctx, p)
	if err != nil {
		return nil, err
	}
	out := make([]Summary, len(rows))
	for i, r := range rows {
		out[i] = ToSummary(r, s.photoBase, true, s.now())
	}
	return out, s.addCounts(ctx, out)
}
