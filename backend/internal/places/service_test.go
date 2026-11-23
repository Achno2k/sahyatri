package places

import (
	"context"
	"math"
	"testing"
)

func TestEncodePolyline(t *testing.T) {
	// Google's documented example (first two points).
	got := EncodePolyline([]LatLng{{38.5, -120.2}, {40.7, -120.95}})
	if want := "_p~iF~ps|U_ulLnnqC"; got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestAutocomplete(t *testing.T) {
	s := NewDev(NewDevRepo())
	ctx := context.Background()

	got, _ := s.Autocomplete(ctx, "  PU ")
	if len(got) == 0 || got[0].Name != "Pune" {
		t.Fatalf("prefix match first: %v", got)
	}
	// No city starts with "pur": substring matches only, in list order.
	got, _ = s.Autocomplete(ctx, "pur")
	if len(got) != 5 || got[0].Name != "Jaipur" || got[4].Name != "Udaipur" {
		t.Fatalf("substring match: %v", got)
	}
	// "na": prefixes Nagpur, Nashik before substrings like Chennai, Panaji.
	got, _ = s.Autocomplete(ctx, "na")
	if len(got) < 4 || got[0].Name != "Nagpur" || got[1].Name != "Nashik" || got[2].Name[:2] == "Na" {
		t.Fatalf("prefix before substring: %v", got)
	}
	got, _ = s.Autocomplete(ctx, "a")
	if len(got) != 10 {
		t.Fatalf("max 10, got %d", len(got))
	}
	got, _ = s.Autocomplete(ctx, "zzz")
	if got == nil || len(got) != 0 {
		t.Fatalf("no match must be an empty slice, got %#v", got)
	}
}

func TestRoute(t *testing.T) {
	s := NewDev(NewDevRepo())
	pune, mumbai := LatLng{18.5204, 73.8567}, LatLng{19.0760, 72.8777}
	r, _ := s.Route(context.Background(), pune, mumbai)
	// Straight line is ~120 km, x 1.3 = ~156 km; 60 km/h = 1 s per 16.67 m.
	if r.DistanceM < 150_000 || r.DistanceM > 162_000 {
		t.Fatalf("distance %d", r.DistanceM)
	}
	if want := r.DistanceM * 3600 / 60_000; r.DurationS < want-1 || r.DurationS > want+1 {
		t.Fatalf("duration %d, want ~%d", r.DurationS, want)
	}
	if r.Polyline != EncodePolyline([]LatLng{pune, mumbai}) {
		t.Fatalf("polyline %q", r.Polyline)
	}
	same, _ := s.Route(context.Background(), pune, pune)
	if same.DistanceM != 0 || same.DurationS != 0 {
		t.Fatalf("same point: %+v", same)
	}
}

func TestDevNearby(t *testing.T) {
	s := NewService(NewDev(NewDevRepo()), nil)
	at := LatLng{18.53, 73.845}
	got, err := s.Nearby(context.Background(), at, 3000)
	if err != nil || len(got) < 5 {
		t.Fatalf("nearby: %v %v", got, err)
	}
	for i, p := range got {
		if p.DistanceM > 3000 || i > 0 && p.DistanceM < got[i-1].DistanceM || p.PlaceID == "" || p.Name == "" || p.Kind == "" {
			t.Fatalf("spot %d: %+v", i, p)
		}
		if d := int(DistanceM(at, LatLng{p.Lat, p.Lng})); d < p.DistanceM-2 || d > p.DistanceM+2 {
			t.Fatalf("distance %d vs point %d", p.DistanceM, d)
		}
	}
	again, _ := s.Nearby(context.Background(), at, 3000)
	if len(again) != len(got) || again[0] != got[0] {
		t.Fatal("not deterministic")
	}
	small, _ := s.Nearby(context.Background(), at, 200)
	if len(small) == 0 || small[len(small)-1].DistanceM > 200 {
		t.Fatalf("radius 200: %+v", small)
	}
}

func TestDevRoutes(t *testing.T) {
	pune, mumbai := LatLng{18.5204, 73.8567}, LatLng{19.0760, 72.8777}
	p := NewDev(NewDevRepo())
	alts, _ := p.Routes(context.Background(), pune, mumbai)
	one, _ := p.Route(context.Background(), pune, mumbai)
	if len(alts) != 3 || alts[0].DistanceM != one.DistanceM || alts[0].Polyline != one.Polyline {
		t.Fatalf("first option is the phase 1 route: %+v vs %+v", alts, one)
	}
	for i, a := range alts {
		if a.Summary == "" || a.Polyline == "" || a.DurationS <= 0 || i > 0 && a.Polyline == alts[0].Polyline {
			t.Fatalf("option %d: %+v", i, a)
		}
	}
	if alts[2].HasTolls != nil || alts[0].HasTolls == nil {
		t.Fatalf("tolls: %v %v", alts[0].HasTolls, alts[2].HasTolls)
	}
}

func TestDecodePolyline(t *testing.T) {
	got := DecodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@") // Google's documented example
	want := []LatLng{{38.5, -120.2}, {40.7, -120.95}, {43.252, -126.453}}
	if len(got) != 3 {
		t.Fatalf("got %v", got)
	}
	for i := range want {
		if math.Abs(got[i].Lat-want[i].Lat) > 1e-9 || math.Abs(got[i].Lng-want[i].Lng) > 1e-9 {
			t.Fatalf("point %d: %v, want %v", i, got[i], want[i])
		}
	}
	if DecodePolyline("") != nil {
		t.Fatal("empty line")
	}
}

func TestTrimPolyline(t *testing.T) {
	length := func(pts []LatLng) (d float64) {
		for i := 1; i < len(pts); i++ {
			d += DistanceM(pts[i-1], pts[i])
		}
		return d
	}
	// A bent line: Pune -> detour -> Mumbai, plus a vertex 500 m in (inside the hidden start).
	a, b := LatLng{18.5314, 73.8446}, LatLng{19.0178, 72.8478}
	near := LatLng{18.5359, 73.8446}
	mid := LatLng{18.9, 73.4}
	full := []LatLng{a, near, mid, b}
	trimmed := DecodePolyline(TrimPolyline(EncodePolyline(full), 1500))
	if len(trimmed) != 3 || trimmed[1] != mid {
		t.Fatalf("kept vertices: %v", trimmed)
	}
	if d := length(full) - length(trimmed); d < 2990 || d > 3010 {
		t.Fatalf("cut %f m, want 3000", d)
	}
	// Measured along the line: the new ends sit 1.5 km along it from the real ends.
	// a -> near is 500 m, so the new start is 1000 m past near towards mid.
	if d := DistanceM(a, near) + DistanceM(near, trimmed[0]); d < 1490 || d > 1510 {
		t.Fatalf("start moved %f m along the line", d)
	}
	if d := DistanceM(b, trimmed[len(trimmed)-1]); d < 1490 || d > 1510 {
		t.Fatalf("end moved %f m", d)
	}
	// Two-point dev lines are cut too.
	two := DecodePolyline(TrimPolyline(EncodePolyline([]LatLng{a, b}), 1500))
	if len(two) != 2 || DistanceM(a, two[0]) < 1490 || DistanceM(b, two[1]) < 1490 {
		t.Fatalf("two points: %v", two)
	}
	// A line across the 180th meridian (22.2 km) keeps the short way: 19.2 km left, ends 1.5 km in.
	east, west := LatLng{0, 179.9}, LatLng{0, -179.9}
	wrap := DecodePolyline(TrimPolyline(EncodePolyline([]LatLng{east, west}), 1500))
	if len(wrap) != 2 || math.Abs(length(wrap)-(DistanceM(east, west)-3000)) > 10 ||
		math.Abs(DistanceM(east, wrap[0])-1500) > 10 || math.Abs(DistanceM(west, wrap[1])-1500) > 10 {
		t.Fatalf("across 180: %v, %.0f m", wrap, length(wrap))
	}
	// Too short to hide both ends, or not a line: nothing.
	if got := TrimPolyline(EncodePolyline([]LatLng{a, {18.55, 73.8446}}), 1500); got != "" { // ~2 km
		t.Fatalf("short line: %q", got)
	}
	if TrimPolyline("", 1500) != "" || TrimPolyline(EncodePolyline([]LatLng{a}), 1500) != "" {
		t.Fatal("degenerate lines")
	}
}
