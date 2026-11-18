package places

import (
	"context"
	"fmt"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Provider is the maps backend: the dev fixtures or Google.
type Provider interface {
	Autocomplete(ctx context.Context, q string) ([]Place, error)
	// Route is the phase 1 single route (GET /places/route).
	Route(ctx context.Context, from, to LatLng) (Route, error)
	// Routes returns 1 to 3 alternatives, the recommended one first.
	Routes(ctx context.Context, from, to LatLng) ([]RouteAlt, error)
	// Nearby returns meeting spots within radiusM of at, nearest first, max 20.
	Nearby(ctx context.Context, at LatLng, radiusM int) ([]NearbyPlace, error)
}

// Service is the places API. Rides read stored route options through Quote.
type Service interface {
	Autocomplete(ctx context.Context, q string) ([]Place, error)
	Route(ctx context.Context, from, to LatLng) (Route, error)
	Nearby(ctx context.Context, at LatLng, radiusM int) ([]NearbyPlace, error)
	// RouteOptions computes alternatives and stores each for the caller for QuoteTTL.
	RouteOptions(ctx context.Context, userID uuid.UUID, from, to LatLng) ([]RouteOption, error)
	// Quote returns a stored option; pgx.ErrNoRows when unknown. Callers check owner and expiry.
	Quote(ctx context.Context, id uuid.UUID) (Quote, error)
}

// QuoteTTL is how long a route option can be published with.
const QuoteTTL = 2 * time.Hour

// ErrUnavailable is a provider failure or timeout.
var ErrUnavailable = httpx.E(http.StatusBadGateway, "places_unavailable", "Maps are unavailable right now. Try again.")

type service struct {
	p      Provider
	quotes QuoteRepo
	now    func() time.Time
}

func NewService(p Provider, quotes QuoteRepo) Service {
	return &service{p: p, quotes: quotes, now: time.Now}
}

func (s *service) Autocomplete(ctx context.Context, q string) ([]Place, error) {
	return s.p.Autocomplete(ctx, q)
}

func (s *service) Route(ctx context.Context, from, to LatLng) (Route, error) {
	return s.p.Route(ctx, from, to)
}

// Nearby keeps the provider's spots within radiusM, nearest first, max 20.
func (s *service) Nearby(ctx context.Context, at LatLng, radiusM int) ([]NearbyPlace, error) {
	spots, err := s.p.Nearby(ctx, at, radiusM)
	if err != nil {
		return nil, err
	}
	out := make([]NearbyPlace, 0, len(spots))
	for _, sp := range spots {
		if sp.DistanceM <= radiusM {
			out = append(out, sp)
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].DistanceM < out[j].DistanceM })
	if len(out) > maxNearby {
		out = out[:maxNearby]
	}
	return out, nil
}

const maxNearby = 20

func (s *service) RouteOptions(ctx context.Context, userID uuid.UUID, from, to LatLng) ([]RouteOption, error) {
	alts, err := s.p.Routes(ctx, from, to)
	if err != nil {
		return nil, err
	}
	if len(alts) == 0 {
		return nil, ErrUnavailable
	}
	if len(alts) > 3 {
		alts = alts[:3]
	}
	now := s.now()
	if err := s.quotes.DeleteExpired(ctx, now); err != nil {
		return nil, err
	}
	out := make([]RouteOption, len(alts))
	for i, a := range alts {
		q := Quote{ID: uuid.Must(uuid.NewV7()), UserID: userID, From: from, To: to, ExpiresAt: now.Add(QuoteTTL), RouteAlt: a}
		if err := s.quotes.Insert(ctx, q); err != nil {
			return nil, err
		}
		out[i] = RouteOption{RouteID: q.ID, RouteAlt: a}
	}
	return out, nil
}

func (s *service) Quote(ctx context.Context, id uuid.UUID) (Quote, error) {
	return s.quotes.Get(ctx, id)
}

type devProvider struct{ repo Repo }

// NewDev returns the dev provider: built-in cities, straight line x 1.3 at 60 km/h, 3 fixed route variants.
func NewDev(repo Repo) Provider { return devProvider{repo} }

const maxSuggestions = 10

// Autocomplete returns prefix matches first, then substring matches, case-insensitive, max 10.
func (s devProvider) Autocomplete(_ context.Context, q string) ([]Place, error) {
	q = strings.ToLower(strings.TrimSpace(q))
	var prefix, sub []Place
	for _, c := range s.repo.Cities() {
		name := strings.ToLower(c.Name)
		switch {
		case strings.HasPrefix(name, q):
			prefix = append(prefix, c)
		case strings.Contains(name, q):
			sub = append(sub, c)
		}
	}
	out := append(prefix, sub...)
	if len(out) > maxSuggestions {
		out = out[:maxSuggestions]
	}
	if out == nil {
		out = []Place{}
	}
	return out, nil
}

func (devProvider) Route(_ context.Context, from, to LatLng) (Route, error) {
	d := int(math.Round(DistanceM(from, to) * 1.3))
	return Route{
		DistanceM: d,
		DurationS: int(math.Round(float64(d) / (60_000.0 / 3600))), // 60 km/h
		Polyline:  EncodePolyline([]LatLng{from, to}),
	}, nil
}

// devVariants: path detour (fraction of the straight line, sideways at the midpoint), road factor, speed.
var devVariants = []struct {
	detour, factor, kmh float64
	summary             string
	tolls               *bool
}{
	{0, 1.3, 60, "via NH 48", ptr(true)},
	{0.15, 1.3, 55, "via State Highway 27", ptr(false)},
	{-0.2, 1.35, 50, "via old town road", nil},
}

func ptr[T any](v T) *T { return &v }

// Routes returns 3 deterministic variants: the direct line first, then two detours either side.
func (devProvider) Routes(_ context.Context, from, to LatLng) ([]RouteAlt, error) {
	out := make([]RouteAlt, len(devVariants))
	for i, v := range devVariants {
		path := []LatLng{from, to}
		if v.detour != 0 {
			// Midpoint pushed sideways by detour x the from-to vector, rotated 90 degrees.
			mid := LatLng{Lat: (from.Lat+to.Lat)/2 - v.detour*(to.Lng-from.Lng), Lng: (from.Lng+to.Lng)/2 + v.detour*(to.Lat-from.Lat)}
			path = []LatLng{from, mid, to}
		}
		var line float64
		for j := 1; j < len(path); j++ {
			line += DistanceM(path[j-1], path[j])
		}
		d := int(math.Round(line * v.factor))
		out[i] = RouteAlt{
			DistanceM: d,
			DurationS: int(math.Round(float64(d) / (v.kmh * 1000 / 3600))),
			Summary:   v.summary,
			HasTolls:  v.tolls,
			Polyline:  EncodePolyline(path),
		}
	}
	return out, nil
}

// devSpots: fixed meeting spots around any point, by bearing (degrees) and fraction of the radius.
var devSpots = []struct {
	bearing, frac float64
	name, kind    string
}{
	{20, 0.08, "Indian Oil Petrol Pump", KindPetrolPump},
	{140, 0.15, "City Metro Station", KindMetroStation},
	{260, 0.25, "Central Bus Stand", KindBusStand},
	{80, 0.35, "HP Petrol Pump", KindPetrolPump},
	{200, 0.45, "Junction Railway Station", KindRailwayStation},
	{320, 0.6, "Bharat Petroleum Fuel Station", KindPetrolPump},
	{110, 0.75, "Market Metro Station", KindMetroStation},
	{230, 0.9, "Highway Bus Stop", KindBusStand},
}

// Nearby returns devSpots scaled to radiusM around at: same input, same output, nearest first.
func (devProvider) Nearby(_ context.Context, at LatLng, radiusM int) ([]NearbyPlace, error) {
	out := make([]NearbyPlace, 0, len(devSpots))
	for i, sp := range devSpots {
		p := offset(at, sp.bearing, sp.frac*float64(radiusM))
		out = append(out, NearbyPlace{
			PlaceID: fmt.Sprintf("dev_%d", i+1), Name: sp.name,
			Address: fmt.Sprintf("Main Road, near %.3f, %.3f", p.Lat, p.Lng), Kind: sp.kind,
			Lat: round6(p.Lat), Lng: round6(p.Lng), DistanceM: int(math.Round(DistanceM(at, p))),
		})
	}
	return out, nil
}

// offset moves p by m metres towards bearing (flat earth; fine for a few km).
func offset(p LatLng, bearing, m float64) LatLng {
	rad := bearing * math.Pi / 180
	dLat := m * math.Cos(rad) / 111_320
	dLng := m * math.Sin(rad) / (111_320 * math.Cos(p.Lat*math.Pi/180))
	return LatLng{Lat: p.Lat + dLat, Lng: p.Lng + dLng}
}

func round6(x float64) float64 { return math.Round(x*1e6) / 1e6 }

// DistanceM is the straight-line distance in metres.
func DistanceM(a, b LatLng) float64 {
	const r = 6_371_000.0
	rad := math.Pi / 180
	dLat := (b.Lat - a.Lat) * rad
	dLng := (b.Lng - a.Lng) * rad
	h := math.Sin(dLat/2)*math.Sin(dLat/2) + math.Cos(a.Lat*rad)*math.Cos(b.Lat*rad)*math.Sin(dLng/2)*math.Sin(dLng/2)
	return 2 * r * math.Asin(math.Sqrt(h))
}

// EncodePolyline is Google's encoded polyline format (precision 1e5).
func EncodePolyline(pts []LatLng) string {
	var b strings.Builder
	var pLat, pLng int
	for _, p := range pts {
		lat, lng := int(math.Round(p.Lat*1e5)), int(math.Round(p.Lng*1e5))
		encodeValue(&b, lat-pLat)
		encodeValue(&b, lng-pLng)
		pLat, pLng = lat, lng
	}
	return b.String()
}

func encodeValue(b *strings.Builder, v int) {
	u := v << 1
	if v < 0 {
		u = ^u
	}
	for u >= 0x20 {
		b.WriteByte(byte((0x20 | (u & 0x1f)) + 63))
		u >>= 5
	}
	b.WriteByte(byte(u + 63))
}

// DecodePolyline parses Google's encoded polyline format (precision 1e5). A malformed tail is ignored.
func DecodePolyline(s string) []LatLng {
	var out []LatLng
	var lat, lng int
	i := 0
	next := func() (int, bool) {
		var v, shift int
		for i < len(s) {
			b := int(s[i]) - 63
			i++
			v |= (b & 0x1f) << shift
			shift += 5
			if b < 0x20 {
				if v&1 != 0 {
					return ^(v >> 1), true
				}
				return v >> 1, true
			}
		}
		return 0, false
	}
	for i < len(s) {
		dLat, ok1 := next()
		dLng, ok2 := next()
		if !ok1 || !ok2 {
			break
		}
		lat, lng = lat+dLat, lng+dLng
		out = append(out, LatLng{Lat: float64(lat) / 1e5, Lng: float64(lng) / 1e5})
	}
	return out
}

// lerp is the point fraction f from a to b, going the short way across the 180th meridian.
func lerp(a, b LatLng, f float64) LatLng {
	dLng := b.Lng - a.Lng
	if dLng > 180 {
		dLng -= 360
	} else if dLng < -180 {
		dLng += 360
	}
	lng := a.Lng + f*dLng
	if lng > 180 {
		lng -= 360
	} else if lng < -180 {
		lng += 360
	}
	return LatLng{Lat: a.Lat + f*(b.Lat-a.Lat), Lng: lng}
}

// TrimPolyline cuts m metres (measured along the line) off both ends of an encoded polyline and
// re-encodes the rest. A line no longer than 2m becomes "" (nothing left that hides both ends).
func TrimPolyline(line string, m float64) string {
	pts := DecodePolyline(line)
	if len(pts) < 2 {
		return ""
	}
	cum := make([]float64, len(pts)) // distance along the line to each vertex
	for i := 1; i < len(pts); i++ {
		cum[i] = cum[i-1] + DistanceM(pts[i-1], pts[i])
	}
	total := cum[len(cum)-1]
	if total <= 2*m {
		return ""
	}
	start, end := m, total-m
	// at returns the point d metres along the line.
	at := func(d float64) LatLng {
		for i := 1; i < len(pts); i++ {
			if d <= cum[i] {
				seg := cum[i] - cum[i-1]
				f := 0.0
				if seg > 0 {
					f = (d - cum[i-1]) / seg
				}
				return lerp(pts[i-1], pts[i], f)
			}
		}
		return pts[len(pts)-1]
	}
	out := []LatLng{at(start)}
	for i := 1; i < len(pts)-1; i++ {
		if cum[i] > start && cum[i] < end {
			out = append(out, pts[i])
		}
	}
	return EncodePolyline(append(out, at(end)))
}
