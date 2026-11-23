package rides

import (
	"math"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type PlacePoint struct {
	Name string  `json:"name"`
	Lat  float64 `json:"lat"`
	Lng  float64 `json:"lng"`
}

type Stop struct {
	Name     string     `json:"name"`
	Lat      float64    `json:"lat"`
	Lng      float64    `json:"lng"`
	ArriveAt *time.Time `json:"arrive_at"`
}

type Driver struct {
	ID          uuid.UUID `json:"id"`
	Name        string    `json:"name"`
	PhotoURL    *string   `json:"photo_url"`
	RatingAvg   *float64  `json:"rating_avg"`
	RatingCount int       `json:"rating_count"`
}

type Vehicle struct {
	Make  string  `json:"make"`
	Model string  `json:"model"`
	Color string  `json:"color"`
	Plate *string `json:"plate"` // driver and confirmed passengers only
}

// Summary is the RideSummary schema (search results, my rides).
type Summary struct {
	ID          uuid.UUID  `json:"id"`
	Driver      Driver     `json:"driver"`
	Vehicle     Vehicle    `json:"vehicle"`
	Origin      PlacePoint `json:"origin"`
	Destination PlacePoint `json:"destination"`
	DepartAt    time.Time  `json:"depart_at"`
	ArriveAt    time.Time  `json:"arrive_at"`
	SeatsTotal  int        `json:"seats_total"`
	SeatsLeft   int        `json:"seats_left"`
	PricePaise  int        `json:"price_paise"`
	FeePaise    int        `json:"fee_paise"`
	Currency    string     `json:"currency"`
	BookingMode string     `json:"booking_mode"`
	Status      string     `json:"status"`
	TripPhase   string     `json:"trip_phase"`
	// BookableUntil and BookingOpen come from the rule bookings.Request enforces.
	BookableUntil time.Time `json:"bookable_until"`
	BookingOpen   bool      `json:"booking_open"`
	// Driver only (GET /me/rides, GET /rides/{id}); null elsewhere.
	PendingRequests *int `json:"pending_requests"`
	ConfirmedSeats  *int `json:"confirmed_seats"`
}

// Trip phases (TripPhase schema). Derived, never stored.
const (
	PhaseNotStarted = "not_started"
	PhaseHeading    = "heading"
	PhaseInProgress = "in_progress"
	PhaseCompleted  = "completed"
	PhaseCancelled  = "cancelled"
)

// TripPhase derives the phase: cancelled/completed/in_progress from status; scheduled with heading_at is heading.
func TripPhase(status dbq.RideStatus, headingAt *time.Time) string {
	switch status {
	case dbq.RideStatusCancelled:
		return PhaseCancelled
	case dbq.RideStatusCompleted:
		return PhaseCompleted
	case dbq.RideStatusInProgress:
		return PhaseInProgress
	}
	if headingAt != nil {
		return PhaseHeading
	}
	return PhaseNotStarted
}

// ApprovalCutoff: approval rides stop taking requests this long before departure (LLD booking rules).
const ApprovalCutoff = 5 * time.Hour

// BookableUntil is the last moment a seat can be requested on a ride.
func BookableUntil(mode dbq.BookingMode, departAt time.Time) time.Time {
	if mode == dbq.BookingModeApproval {
		return departAt.Add(-ApprovalCutoff)
	}
	return departAt
}

// Bookable reports whether the ride takes requests at now, ignoring seats.
func Bookable(status dbq.RideStatus, mode dbq.BookingMode, departAt, now time.Time) bool {
	return status == dbq.RideStatusScheduled && now.Before(BookableUntil(mode, departAt))
}

type BookingRef struct {
	ID     uuid.UUID `json:"id"`
	Status string    `json:"status"`
	Seats  int       `json:"seats"`
}

// MeetingPoint is an exact pickup or drop point (driver and confirmed/completed passengers only).
type MeetingPoint struct {
	Name    string  `json:"name"`
	Address string  `json:"address"`
	Lat     float64 `json:"lat"`
	Lng     float64 `json:"lng"`
	Note    *string `json:"note"`
}

// Ride is the full Ride schema.
type Ride struct {
	Summary
	DistanceM       int           `json:"distance_m"`
	DurationS       int           `json:"duration_s"`
	RoutePolyline   string        `json:"route_polyline"`
	RouteSummary    *string       `json:"route_summary"`
	RouteHasTolls   *bool         `json:"route_has_tolls"`
	Pickup          *MeetingPoint `json:"pickup"`
	Drop            *MeetingPoint `json:"drop"`
	HeadingAt       *time.Time    `json:"heading_at"`
	StartedAt       *time.Time    `json:"started_at"`
	Note            *string       `json:"note"`
	Stops           []Stop        `json:"stops"`
	IsDriver        bool          `json:"is_driver"`
	HasLiveBookings bool          `json:"has_live_bookings"`
	MyBooking       *BookingRef   `json:"my_booking"`
	CancelledAt     *time.Time    `json:"cancelled_at"`
	CompletedAt     *time.Time    `json:"completed_at"`
	CreatedAt       time.Time     `json:"created_at"`
}

type listResponse struct {
	Items []Summary `json:"items"`
}

// SummaryRow is the shared select list of RidesGetSummary, RidesListByDriver and SearchRides.
type SummaryRow = dbq.RidesListByDriverRow

// ToSummary maps a row. Plate is shown only when showPlate.
func ToSummary(r SummaryRow, photoBase string, showPlate bool, now time.Time) Summary {
	s := Summary{
		ID: r.ID,
		Driver: Driver{ID: r.DriverID, Name: r.DriverName, PhotoURL: photoURL(photoBase, r.DriverPhotoKey),
			RatingAvg: r.DriverRatingAvg, RatingCount: int(r.DriverRatingCount)},
		Vehicle:     Vehicle{Make: r.VehicleMake, Model: r.VehicleModel, Color: r.VehicleColor},
		Origin:      PlacePoint{r.OriginName, r.OriginLat, r.OriginLng},
		Destination: PlacePoint{r.DestName, r.DestLat, r.DestLng},
		DepartAt:    r.DepartAt.UTC(),
		ArriveAt:    r.DepartAt.Add(time.Duration(r.DurationS) * time.Second).UTC(),
		SeatsTotal:  int(r.SeatsTotal),
		SeatsLeft:   int(r.SeatsLeft),
		PricePaise:  int(r.PricePaise),
		FeePaise:    int(r.FeePaise),
		Currency:    r.Currency,
		BookingMode: string(r.BookingMode),
		Status:      string(r.Status),
		TripPhase:   TripPhase(r.Status, r.HeadingAt),

		BookableUntil: BookableUntil(r.BookingMode, r.DepartAt).UTC(),
		BookingOpen:   r.SeatsLeft > 0 && Bookable(r.Status, r.BookingMode, r.DepartAt, now),
	}
	if showPlate {
		s.Vehicle.Plate = &r.VehiclePlate
	}
	return s
}

func photoURL(base string, key *string) *string {
	if key == nil {
		return nil
	}
	u := base + "/" + *key
	return &u
}

// PointIn is a request place point. Pointers make a missing or null lat/lng a 422, not 0.
type PointIn struct {
	Name string   `json:"name"`
	Lat  *float64 `json:"lat"`
	Lng  *float64 `json:"lng"`
}

// StopIn is a request stop.
type StopIn struct {
	PointIn
	ArriveAt *time.Time `json:"arrive_at"`
}

// point is the validated value; call only after Validate.
func (p PointIn) point() PlacePoint { return PlacePoint{p.Name, *p.Lat, *p.Lng} }

// MeetingPointIn is the MeetingPointInput schema.
type MeetingPointIn struct {
	Name    string   `json:"name"`
	Address *string  `json:"address"`
	Lat     *float64 `json:"lat"`
	Lng     *float64 `json:"lng"`
	Note    *string  `json:"note"`
}

func (m *MeetingPointIn) latLng() places.LatLng { return places.LatLng{Lat: *m.Lat, Lng: *m.Lng} }

// CreateRequest is the RideCreate body.
type CreateRequest struct {
	VehicleID   uuid.UUID       `json:"vehicle_id"`
	Origin      PointIn         `json:"origin"`
	Destination PointIn         `json:"destination"`
	Pickup      *MeetingPointIn `json:"pickup"`
	Drop        *MeetingPointIn `json:"drop"`
	RouteID     uuid.UUID       `json:"route_id"`
	DepartAt    time.Time       `json:"depart_at"`
	SeatsTotal  int             `json:"seats_total"`
	PricePaise  *int            `json:"price_paise"`
	BookingMode string          `json:"booking_mode"`
	Note        *string         `json:"note"`
	Stops       []StopIn        `json:"stops"`
}

func (c *CreateRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(c.VehicleID != uuid.Nil, "vehicle_id", "required")
	checkPoint(v, "origin", c.Origin)
	checkPoint(v, "destination", c.Destination)
	if c.Origin.Lat != nil && c.Origin.Lng != nil && c.Destination.Lat != nil && c.Destination.Lng != nil {
		o, d := c.Origin.point(), c.Destination.point()
		v.Check(places.DistanceM(places.LatLng{Lat: o.Lat, Lng: o.Lng}, places.LatLng{Lat: d.Lat, Lng: d.Lng}) >= minRideM,
			"destination", "must be at least 10 km from the origin")
	}
	pickupOK := checkMeetingPoint(v, "pickup", c.Pickup)
	dropOK := checkMeetingPoint(v, "drop", c.Drop)
	if pickupOK && validPoint(c.Origin) {
		v.Check(places.DistanceM(c.Pickup.latLng(), c.Origin.latLng()) <= maxMeetingM, "pickup", "must be within 25 km of the origin")
	}
	if dropOK && validPoint(c.Destination) {
		v.Check(places.DistanceM(c.Drop.latLng(), c.Destination.latLng()) <= maxMeetingM, "drop", "must be within 25 km of the destination")
	}
	v.Check(c.RouteID != uuid.Nil, "route_id", "required")
	v.Check(!c.DepartAt.IsZero(), "depart_at", "required")
	v.Check(c.SeatsTotal >= 1 && c.SeatsTotal <= 6, "seats_total", "must be 1 to 6")
	v.Check(c.PricePaise != nil && validPrice(*c.PricePaise), "price_paise", priceMsg)
	v.Check(validMode(c.BookingMode), "booking_mode", "must be instant or approval")
	v.Check(c.Note == nil || utf8.RuneCountInString(*c.Note) <= 1000, "note", "max 1000 characters")
	v.Check(len(c.Stops) <= 5, "stops", "max 5")
	for _, s := range c.Stops {
		checkPoint(v, "stops", s.PointIn)
	}
	return v.Err()
}

func checkPoint(v httpx.Fields, field string, p PointIn) {
	v.Check(p.Name != "" && utf8.RuneCountInString(p.Name) <= 200, field+".name", "must be 1 to 200 characters")
	v.Check(p.Lat != nil && p.Lng != nil && places.ValidLatLng(*p.Lat, *p.Lng), field, "lat (-90 to 90) and lng (-180 to 180) are required")
}

func validPoint(p PointIn) bool {
	return p.Lat != nil && p.Lng != nil && places.ValidLatLng(*p.Lat, *p.Lng)
}

func (p PointIn) latLng() places.LatLng { return places.LatLng{Lat: *p.Lat, Lng: *p.Lng} }

// checkMeetingPoint validates a required MeetingPointInput and reports whether its lat/lng are usable.
func checkMeetingPoint(v httpx.Fields, field string, m *MeetingPointIn) bool {
	if m == nil {
		v.Check(false, field, "required")
		return false
	}
	v.Check(m.Name != "" && utf8.RuneCountInString(m.Name) <= 200, field+".name", "must be 1 to 200 characters")
	v.Check(m.Address != nil && utf8.RuneCountInString(*m.Address) <= 300, field+".address", "required, max 300 characters")
	v.Check(m.Note == nil || utf8.RuneCountInString(*m.Note) <= 300, field+".note", "max 300 characters")
	ok := m.Lat != nil && m.Lng != nil && places.ValidLatLng(*m.Lat, *m.Lng)
	v.Check(ok, field, "lat (-90 to 90) and lng (-180 to 180) are required")
	return ok
}

// maxMeetingM: the pickup must be this close to the origin area, the drop to the destination area.
const maxMeetingM = 25_000

// minRideM is the shortest allowed straight line between origin and destination.
const minRideM = 10_000

const priceMsg = "must be 0 to 2147483647"

// validPrice bounds price_paise to the int column (storage limit, not a business cap).
func validPrice(p int) bool { return p >= 0 && p <= math.MaxInt32 }

func validMode(m string) bool {
	return m == string(dbq.BookingModeInstant) || m == string(dbq.BookingModeApproval)
}

// PatchRequest is the RidePatch body. Only note may be null.
type PatchRequest struct {
	Note        httpx.Opt[string]    `json:"note"`
	DepartAt    httpx.Opt[time.Time] `json:"depart_at"`
	SeatsTotal  httpx.Opt[int]       `json:"seats_total"`
	PricePaise  httpx.Opt[int]       `json:"price_paise"`
	BookingMode httpx.Opt[string]    `json:"booking_mode"`
	VehicleID   httpx.Opt[uuid.UUID] `json:"vehicle_id"`
}

// locked reports whether any field other than note is set.
func (p *PatchRequest) locked() bool {
	return p.DepartAt.Set || p.SeatsTotal.Set || p.PricePaise.Set || p.BookingMode.Set || p.VehicleID.Set
}

func (p *PatchRequest) Validate() error {
	v := httpx.Fields{}
	if !p.Note.Set && !p.locked() {
		return httpx.Invalid("body", "at least one field is required")
	}
	v.Check(p.Note.Null || utf8.RuneCountInString(p.Note.V) <= 1000, "note", "max 1000 characters")
	v.Check(!p.DepartAt.Null, "depart_at", "cannot be null")
	v.Check(!p.SeatsTotal.Null && (!p.SeatsTotal.Set || p.SeatsTotal.V >= 1 && p.SeatsTotal.V <= 6), "seats_total", "must be 1 to 6")
	v.Check(!p.PricePaise.Null && validPrice(p.PricePaise.V), "price_paise", priceMsg)
	v.Check(!p.BookingMode.Null && (!p.BookingMode.Set || validMode(p.BookingMode.V)), "booking_mode", "must be instant or approval")
	v.Check(!p.VehicleID.Null && (!p.VehicleID.Set || p.VehicleID.V != uuid.Nil), "vehicle_id", "required")
	return v.Err()
}
