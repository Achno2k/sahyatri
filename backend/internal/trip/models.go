// Package trip is the live part of a ride: the driver heading to the pickup, driver and passenger
// locations, the live snapshot, passenger quick signals, and purging old trails.
// Start and end belong to the bookings module.
package trip

import (
	"fmt"
	"net/http"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

const (
	JobPurgeTrails = "purge_trails"
	purgeEvery     = time.Hour

	headingWindow  = 30 * time.Minute // heading allowed from depart_at - 30 min
	maxPostsPerMin = 12               // location posts per minute per ride / per booking
	trailEvery     = 30 * time.Second // trail keeps about one point per 30 s
	staleAfter     = 10 * time.Minute // points older than the latest by more than this are dropped
	maxFuture      = 60 * time.Second // recorded_at may be at most this far in the future
	clockSkew      = 60 * time.Second // device clocks lag the server: points this close before heading_at still count
	maxBatch       = 20
	roadFactor     = 1.3 // straight line x 1.3 approximates road distance to the pickup
)

var (
	errTooEarly     = httpx.E(http.StatusConflict, "too_early", "You can start heading 30 minutes before departure.")
	errInvalidState = httpx.E(http.StatusConflict, "invalid_state", "This ride is not in the right state for this.")
	errTrackingOff  = httpx.E(http.StatusConflict, "tracking_off", "Location sharing is off for this ride. Stop sending.")
)

func errRateLimited(retryAfter time.Duration) error {
	s := int((retryAfter + time.Second - 1) / time.Second)
	if s < 1 {
		s = 1
	}
	return &httpx.Error{Status: http.StatusTooManyRequests, Code: "rate_limited", Message: "Too many location updates. Slow down.", RetryAfter: s}
}

// beforeHeading reports whether a point was recorded before the driver set off, allowing for device clock skew.
func beforeHeading(recordedAt time.Time, headingAt *time.Time) bool {
	return headingAt != nil && recordedAt.Before(headingAt.Add(-clockSkew))
}

// PointIn is the LocationPoint schema. Pointers make a missing lat/lng/recorded_at a 422, not a zero.
type PointIn struct {
	Lat        *float64   `json:"lat"`
	Lng        *float64   `json:"lng"`
	AccuracyM  *float64   `json:"accuracy_m"`
	SpeedMps   *float64   `json:"speed_mps"`
	HeadingDeg *float64   `json:"heading_deg"`
	RecordedAt *time.Time `json:"recorded_at"`
}

func (p *PointIn) Validate() error {
	v := httpx.Fields{}
	p.check(v, "", time.Now())
	return v.Err()
}

// check records p's problems under prefix ("" for a bare point, "points[2]." in a batch).
func (p *PointIn) check(v httpx.Fields, prefix string, now time.Time) {
	v.Check(p.Lat != nil && *p.Lat >= -90 && *p.Lat <= 90, prefix+"lat", "required, -90 to 90")
	v.Check(p.Lng != nil && *p.Lng >= -180 && *p.Lng <= 180, prefix+"lng", "required, -180 to 180")
	if p.Lat != nil && p.Lng != nil {
		v.Check(*p.Lat != 0 || *p.Lng != 0, prefix+"lat", "0,0 is not a real position")
	}
	v.Check(p.AccuracyM == nil || *p.AccuracyM >= 0, prefix+"accuracy_m", "must be 0 or more")
	v.Check(p.SpeedMps == nil || *p.SpeedMps >= 0, prefix+"speed_mps", "must be 0 or more")
	v.Check(p.HeadingDeg == nil || (*p.HeadingDeg >= 0 && *p.HeadingDeg <= 360), prefix+"heading_deg", "must be 0 to 360")
	v.Check(p.RecordedAt != nil, prefix+"recorded_at", "required")
	if p.RecordedAt != nil {
		v.Check(!p.RecordedAt.After(now.Add(maxFuture)), prefix+"recorded_at", "must not be more than 60 s in the future")
	}
}

// point is the validated value; call only after Validate.
func (p *PointIn) point() Point {
	return Point{Lat: *p.Lat, Lng: *p.Lng, AccuracyM: f32(p.AccuracyM), SpeedMps: f32(p.SpeedMps),
		HeadingDeg: f32(p.HeadingDeg), RecordedAt: p.RecordedAt.UTC()}
}

func f32(v *float64) *float32 {
	if v == nil {
		return nil
	}
	f := float32(*v)
	return &f
}

// LocationRequest is the POST /rides/{id}/location body.
type LocationRequest struct {
	Points []PointIn `json:"points"`
}

func (r *LocationRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(len(r.Points) >= 1 && len(r.Points) <= maxBatch, "points", "must have 1 to 20 points")
	now := time.Now()
	for i := range r.Points {
		r.Points[i].check(v, fmt.Sprintf("points[%d].", i), now)
	}
	return v.Err()
}

// SignalRequest is the POST /bookings/{id}/signal body.
type SignalRequest struct {
	Kind        string `json:"kind"`
	ClientMsgID string `json:"client_msg_id"`
}

var signalBodies = map[string]string{"here": "I'm here", "late": "Running late"}

func (s *SignalRequest) Validate() error {
	v := httpx.Fields{}
	_, ok := signalBodies[s.Kind]
	v.Check(ok, "kind", "must be here or late")
	v.Check(len(s.ClientMsgID) >= 1 && len(s.ClientMsgID) <= 64, "client_msg_id", "must be 1 to 64 characters")
	return v.Err()
}

// Point is a stored location fix.
type Point struct {
	Lat, Lng                        float64
	AccuracyM, SpeedMps, HeadingDeg *float32
	RecordedAt                      time.Time
}

func (p Point) latLng() places.LatLng { return places.LatLng{Lat: p.Lat, Lng: p.Lng} }

// LivePoint is the LivePoint schema.
type LivePoint struct {
	Lat        float64   `json:"lat"`
	Lng        float64   `json:"lng"`
	AccuracyM  *float64  `json:"accuracy_m"`
	SpeedMps   *float64  `json:"speed_mps"`
	HeadingDeg *float64  `json:"heading_deg"`
	RecordedAt time.Time `json:"recorded_at"`
}

func toLivePoint(p Point) LivePoint {
	return LivePoint{Lat: p.Lat, Lng: p.Lng, AccuracyM: f64(p.AccuracyM), SpeedMps: f64(p.SpeedMps),
		HeadingDeg: f64(p.HeadingDeg), RecordedAt: p.RecordedAt.UTC()}
}

func f64(v *float32) *float64 {
	if v == nil {
		return nil
	}
	f := float64(*v)
	return &f
}

type LivePassenger struct {
	BookingID uuid.UUID         `json:"booking_id"`
	Passenger users.UserSummary `json:"passenger"`
	Seats     int               `json:"seats"`
	Point     *LivePoint        `json:"point"`
}

// LiveSnapshot is GET /rides/{id}/live.
type LiveSnapshot struct {
	RideID        uuid.UUID           `json:"ride_id"`
	Status        string              `json:"status"`
	TripPhase     string              `json:"trip_phase"`
	DepartAt      time.Time           `json:"depart_at"`
	HeadingAt     *time.Time          `json:"heading_at"`
	StartedAt     *time.Time          `json:"started_at"`
	CompletedAt   *time.Time          `json:"completed_at"`
	LatestPoint   *LivePoint          `json:"latest_point"`
	EtaS          *int                `json:"eta_s"`
	EtaTo         *string             `json:"eta_to"`
	RoutePolyline string              `json:"route_polyline"`
	Origin        rides.PlacePoint    `json:"origin"`
	Destination   rides.PlacePoint    `json:"destination"`
	Pickup        *rides.MeetingPoint `json:"pickup"`
	Drop          *rides.MeetingPoint `json:"drop"`
	Passengers    []LivePassenger     `json:"passengers"`
}

// WebSocket frames (WsRideTrip, WsRideLocation, WsPassengerLocation).
type rideTripFrame struct {
	Type      string    `json:"type"`
	RideID    uuid.UUID `json:"ride_id"`
	TripPhase string    `json:"trip_phase"`
	At        time.Time `json:"at"`
}

type rideLocationFrame struct {
	Type   string    `json:"type"`
	RideID uuid.UUID `json:"ride_id"`
	Point  LivePoint `json:"point"`
	EtaS   *int      `json:"eta_s"`
	EtaTo  *string   `json:"eta_to"`
}

type passengerLocationFrame struct {
	Type        string    `json:"type"`
	RideID      uuid.UUID `json:"ride_id"`
	BookingID   uuid.UUID `json:"booking_id"`
	PassengerID uuid.UUID `json:"passenger_id"`
	Point       LivePoint `json:"point"`
}
