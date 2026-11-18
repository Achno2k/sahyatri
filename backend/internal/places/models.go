package places

import (
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// LatLng is a WGS84 point.
type LatLng struct {
	Lat float64 `json:"lat"`
	Lng float64 `json:"lng"`
}

// Place is one autocomplete suggestion.
type Place struct {
	Name        string  `json:"name"`
	Description string  `json:"description"`
	Lat         float64 `json:"lat"`
	Lng         float64 `json:"lng"`
}

// Route is a driving route between two points (phase 1 GET /places/route).
type Route struct {
	DistanceM int    `json:"distance_m"`
	DurationS int    `json:"duration_s"`
	Polyline  string `json:"polyline"`
}

// RouteAlt is one provider route alternative.
type RouteAlt struct {
	DistanceM int    `json:"distance_m"`
	DurationS int    `json:"duration_s"`
	Summary   string `json:"summary"`
	HasTolls  *bool  `json:"has_tolls"` // nil when the provider does not say
	Polyline  string `json:"polyline"`
}

// RouteOption is the RouteOption schema: a stored alternative the caller can publish with.
type RouteOption struct {
	RouteID uuid.UUID `json:"route_id"`
	RouteAlt
}

// Quote is a stored route option (route_quotes row).
type Quote struct {
	ID        uuid.UUID
	UserID    uuid.UUID
	From, To  LatLng
	ExpiresAt time.Time
	RouteAlt
}

// NearbyPlace is a meeting spot near a point.
type NearbyPlace struct {
	PlaceID   string  `json:"place_id"`
	Name      string  `json:"name"`
	Address   string  `json:"address"`
	Kind      string  `json:"kind"` // petrol_pump, metro_station, railway_station, bus_stand, other
	Lat       float64 `json:"lat"`
	Lng       float64 `json:"lng"`
	DistanceM int     `json:"distance_m"`
}

// Nearby place kinds.
const (
	KindPetrolPump     = "petrol_pump"
	KindMetroStation   = "metro_station"
	KindRailwayStation = "railway_station"
	KindBusStand       = "bus_stand"
	KindOther          = "other"
)

type placesResponse struct {
	Items []Place `json:"items"`
}

type routeOptionsResponse struct {
	Items []RouteOption `json:"items"`
}

type nearbyResponse struct {
	Items []NearbyPlace `json:"items"`
}

// RouteRequest is the POST /places/route body. Pointers make a missing lat/lng a 422, not 0.
type RouteRequest struct {
	From *LatLngIn `json:"from"`
	To   *LatLngIn `json:"to"`
}

// LatLngIn is a request point.
type LatLngIn struct {
	Lat *float64 `json:"lat"`
	Lng *float64 `json:"lng"`
}

func (p *LatLngIn) valid() bool {
	return p != nil && p.Lat != nil && p.Lng != nil && ValidLatLng(*p.Lat, *p.Lng)
}

// point is the validated value; call only after Validate.
func (p *LatLngIn) point() LatLng { return LatLng{Lat: *p.Lat, Lng: *p.Lng} }

func (r *RouteRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(r.From.valid(), "from", "lat (-90 to 90) and lng (-180 to 180) are required")
	v.Check(r.To.valid(), "to", "lat (-90 to 90) and lng (-180 to 180) are required")
	return v.Err()
}

// ValidLatLng reports whether lat and lng are in range.
func ValidLatLng(lat, lng float64) bool {
	return lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
}
