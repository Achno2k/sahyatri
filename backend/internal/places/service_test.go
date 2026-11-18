package places

import (
	"context"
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
