package places

import (
	"context"
	"math"
	"strings"
)

// Service suggests places and computes routes. Rides call Route server side on publish.
type Service interface {
	Autocomplete(ctx context.Context, q string) ([]Place, error)
	Route(ctx context.Context, from, to LatLng) (Route, error)
}

// shortcut: dev provider only (PLACES_DEV_MODE); add the Google Places/Routes impl before launch.
type devService struct{ repo Repo }

// NewDev returns the dev provider: built-in cities, straight line x 1.3 at 60 km/h.
func NewDev(repo Repo) Service { return devService{repo} }

const maxSuggestions = 10

// Autocomplete returns prefix matches first, then substring matches, case-insensitive, max 10.
func (s devService) Autocomplete(_ context.Context, q string) ([]Place, error) {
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

func (devService) Route(_ context.Context, from, to LatLng) (Route, error) {
	d := int(math.Round(DistanceM(from, to) * 1.3))
	return Route{
		DistanceM: d,
		DurationS: int(math.Round(float64(d) / (60_000.0 / 3600))), // 60 km/h
		Polyline:  EncodePolyline([]LatLng{from, to}),
	}, nil
}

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
