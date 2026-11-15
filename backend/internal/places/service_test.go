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
