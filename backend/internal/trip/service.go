package trip

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/chat"
	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

type Service interface {
	Heading(ctx context.Context, userID, rideID uuid.UUID) (rides.Ride, error)
	RideLocation(ctx context.Context, userID, rideID uuid.UUID, pts []Point) (accepted int, err error)
	Live(ctx context.Context, userID, rideID uuid.UUID) (LiveSnapshot, error)
	BookingLocation(ctx context.Context, userID, bookingID uuid.UUID, p Point) error
	// Signal sends "I'm here" / "Running late" as a chat message from the passenger. created is false for a repeat.
	Signal(ctx context.Context, userID, bookingID uuid.UUID, in SignalRequest) (msg chat.Message, created bool, err error)
	// PurgeTrails is the purge_trails job (hourly, reschedules itself).
	PurgeTrails(ctx context.Context, _ json.RawMessage) error
}

// Rides loads a ride as the caller sees it (rides.Service).
type Rides interface {
	Get(ctx context.Context, userID, rideID uuid.UUID) (rides.Ride, error)
}

// Chat opens a booking's conversation and sends a message through the normal path (chat.Service).
type Chat interface {
	OpenForBooking(ctx context.Context, callerID, bookingID uuid.UUID) (chat.Conversation, error)
	Send(ctx context.Context, senderID, convID uuid.UUID, req chat.SendRequest) (chat.Message, bool, error)
}

// Publisher sends a frame to every socket of the users (chat.Hub).
type Publisher interface {
	Publish(v any, userIDs ...uuid.UUID)
}

type service struct {
	repo   Repo
	rides  Rides
	chat   Chat
	hub    Publisher
	photos users.Photos
	rideRL *limiter
	bookRL *limiter
	now    func() time.Time
}

func NewService(repo Repo, r Rides, c Chat, hub Publisher, photos users.Photos) Service {
	return &service{repo: repo, rides: r, chat: c, hub: hub, photos: photos,
		rideRL: newLimiter(maxPostsPerMin, time.Minute), bookRL: newLimiter(maxPostsPerMin, time.Minute), now: time.Now}
}

func (s *service) Heading(ctx context.Context, userID, rideID uuid.UUID) (rides.Ride, error) {
	res, err := s.repo.Heading(ctx, userID, rideID, s.now())
	if err != nil {
		return rides.Ride{}, err
	}
	if res.Changed {
		s.hub.Publish(rideTripFrame{Type: "ride_trip", RideID: rideID, TripPhase: rides.PhaseHeading, At: res.At},
			append(res.Passengers, userID)...)
	}
	return s.rides.Get(ctx, userID, rideID)
}

func (s *service) RideLocation(ctx context.Context, userID, rideID uuid.UUID, pts []Point) (int, error) {
	ride, err := s.repo.Ride(ctx, rideID)
	if err != nil {
		return 0, err
	}
	if ride.DriverID != userID {
		return 0, httpx.ErrNotFound
	}
	phase := rides.TripPhase(ride.Status, ride.HeadingAt)
	if phase != rides.PhaseHeading && phase != rides.PhaseInProgress {
		return 0, errTrackingOff
	}
	if ok, wait := s.rideRL.allow(rideID.String()); !ok {
		return 0, errRateLimited(wait)
	}
	st, err := s.repo.StoreRidePoints(ctx, rideID, ride.HeadingAt, pts)
	if err != nil || st.Latest == nil {
		return st.Accepted, err
	}
	passengers, err := s.repo.ConfirmedPassengers(ctx, rideID)
	if err != nil {
		return st.Accepted, err
	}
	etaS, etaTo := eta(etaFor(ride, phase), st.Latest.latLng())
	s.hub.Publish(rideLocationFrame{Type: "ride_location", RideID: rideID, Point: toLivePoint(*st.Latest), EtaS: etaS, EtaTo: etaTo},
		append(passengers, userID)...)
	return st.Accepted, nil
}

func etaFor(r dbq.TripGetRideRow, phase string) etaInput {
	in := etaInput{phase: phase, distanceM: r.DistanceM, durationS: r.DurationS, polyline: r.RoutePolyline,
		pickup: places.LatLng{Lat: r.OriginLat, Lng: r.OriginLng}, drop: places.LatLng{Lat: r.DestLat, Lng: r.DestLng}}
	if r.PickupName != nil {
		in.pickup = places.LatLng{Lat: r.PickupLat, Lng: r.PickupLng}
	}
	if r.DropName != nil {
		in.drop = places.LatLng{Lat: r.DropLat, Lng: r.DropLng}
	}
	return in
}

func (s *service) Live(ctx context.Context, userID, rideID uuid.UUID) (LiveSnapshot, error) {
	r, err := s.repo.Ride(ctx, rideID)
	if err != nil {
		return LiveSnapshot{}, err
	}
	isDriver := r.DriverID == userID
	if !isDriver {
		st, err := s.repo.MyBookingStatus(ctx, rideID, userID)
		if err != nil {
			return LiveSnapshot{}, err
		}
		if st != dbq.BookingStatusConfirmed && st != dbq.BookingStatusCompleted {
			return LiveSnapshot{}, httpx.ErrNotFound
		}
	}
	phase := rides.TripPhase(r.Status, r.HeadingAt)
	out := LiveSnapshot{
		RideID: r.ID, Status: string(r.Status), TripPhase: phase, DepartAt: r.DepartAt.UTC(),
		HeadingAt: utc(r.HeadingAt), StartedAt: utc(r.StartedAt), CompletedAt: utc(r.CompletedAt),
		RoutePolyline: r.RoutePolyline,
		Origin:        rides.PlacePoint{Name: r.OriginName, Lat: r.OriginLat, Lng: r.OriginLng},
		Destination:   rides.PlacePoint{Name: r.DestName, Lat: r.DestLat, Lng: r.DestLng},
		Pickup:        meetingPoint(r.PickupName, r.PickupAddress, r.PickupLat, r.PickupLng, r.PickupNote),
		Drop:          meetingPoint(r.DropName, r.DropAddress, r.DropLat, r.DropLng, r.DropNote),
		Passengers:    []LivePassenger{},
	}
	latest, err := s.repo.RideLive(ctx, rideID)
	if err != nil {
		return LiveSnapshot{}, err
	}
	if latest != nil {
		lp := toLivePoint(*latest)
		out.LatestPoint = &lp
		out.EtaS, out.EtaTo = eta(etaFor(r, phase), latest.latLng())
	}
	if !isDriver {
		return out, nil
	}
	rows, err := s.repo.LivePassengers(ctx, rideID)
	if err != nil {
		return LiveSnapshot{}, err
	}
	for _, p := range rows {
		lp := LivePassenger{BookingID: p.BookingID, Seats: int(p.Seats),
			Passenger: users.UserSummary{ID: p.PassengerID, Name: p.PassengerName, PhotoURL: s.photos.URL(p.PassengerPhotoKey)}}
		if phase == rides.PhaseHeading && p.HasPoint && p.RecordedAt != nil {
			pt := toLivePoint(Point{Lat: p.Lat, Lng: p.Lng, AccuracyM: p.AccuracyM, SpeedMps: p.SpeedMps, HeadingDeg: p.HeadingDeg, RecordedAt: *p.RecordedAt})
			lp.Point = &pt
		}
		out.Passengers = append(out.Passengers, lp)
	}
	return out, nil
}

func meetingPoint(name, address *string, lat, lng float64, note *string) *rides.MeetingPoint {
	if name == nil {
		return nil // ride published before phase 2a
	}
	m := &rides.MeetingPoint{Name: *name, Lat: lat, Lng: lng, Note: note}
	if address != nil {
		m.Address = *address
	}
	return m
}

func utc(t *time.Time) *time.Time {
	if t == nil {
		return nil
	}
	u := t.UTC()
	return &u
}

func (s *service) BookingLocation(ctx context.Context, userID, bookingID uuid.UUID, p Point) error {
	b, err := s.repo.Booking(ctx, bookingID)
	if err != nil {
		return err
	}
	if b.PassengerID != userID {
		return httpx.ErrNotFound
	}
	if b.Status != dbq.BookingStatusConfirmed || rides.TripPhase(b.RideStatus, b.HeadingAt) != rides.PhaseHeading {
		return errTrackingOff
	}
	if ok, wait := s.bookRL.allow(bookingID.String()); !ok {
		return errRateLimited(wait)
	}
	if beforeHeading(p.RecordedAt, b.HeadingAt) {
		return nil // recorded before the driver set off: dropped, not an error
	}
	moved, err := s.repo.StoreBookingPoint(ctx, bookingID, p)
	if err != nil || !moved {
		return err
	}
	s.hub.Publish(passengerLocationFrame{Type: "passenger_location", RideID: b.RideID, BookingID: bookingID, PassengerID: userID,
		Point: toLivePoint(p)}, b.DriverID)
	return nil
}

func (s *service) Signal(ctx context.Context, userID, bookingID uuid.UUID, in SignalRequest) (chat.Message, bool, error) {
	b, err := s.repo.Booking(ctx, bookingID)
	if err != nil {
		return chat.Message{}, false, err
	}
	if b.PassengerID != userID {
		return chat.Message{}, false, httpx.ErrNotFound
	}
	// A repeat returns the stored message even after the booking or ride moved on (a retry of a send that worked).
	sent, err := s.repo.SentMessage(ctx, b.RideID, userID, in.ClientMsgID)
	if err != nil {
		return chat.Message{}, false, err
	}
	if sent != nil {
		return *sent, false, nil
	}
	if b.Status != dbq.BookingStatusConfirmed || b.RideStatus != dbq.RideStatusScheduled {
		return chat.Message{}, false, errInvalidState
	}
	conv, err := s.chat.OpenForBooking(ctx, userID, bookingID)
	if err != nil {
		return chat.Message{}, false, err
	}
	// The normal send path stores it, publishes the `message` frame and pushes it to the driver.
	return s.chat.Send(ctx, userID, conv.ID, chat.SendRequest{ClientMsgID: in.ClientMsgID, Body: signalBodies[in.Kind]})
}

func (s *service) PurgeTrails(ctx context.Context, _ json.RawMessage) error {
	return s.repo.Purge(ctx, s.now().Add(purgeEvery))
}

// StartPurge makes sure one pending purge_trails job exists. Call once at startup.
func StartPurge(ctx context.Context, repo Repo) error {
	if err := repo.EnsurePurgeJob(ctx); err != nil {
		return fmt.Errorf("trip: seed purge_trails job: %w", err)
	}
	return nil
}
