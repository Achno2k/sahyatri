package trip

import (
	"math"
	"testing"
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

func TestDecodePolyline(t *testing.T) {
	in := []places.LatLng{{Lat: 18.53, Lng: 73.845}, {Lat: 18.75, Lng: 73.4}, {Lat: 19.019, Lng: 72.843}, {Lat: -33.5, Lng: -70.25}}
	out := decodePolyline(places.EncodePolyline(in))
	if len(out) != len(in) {
		t.Fatalf("got %d points", len(out))
	}
	for i := range in {
		if math.Abs(out[i].Lat-in[i].Lat) > 1e-5 || math.Abs(out[i].Lng-in[i].Lng) > 1e-5 {
			t.Fatalf("point %d: %v want %v", i, out[i], in[i])
		}
	}
	if got := decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@"); len(got) != 3 || got[2].Lat != 43.252 || got[2].Lng != -126.453 {
		t.Fatalf("google sample %v", got) // the format's documented example
	}
	if got := decodePolyline("_p~iF~ps|U_ul"); len(got) != 1 {
		t.Fatalf("truncated tail: %v", got)
	}
}

func TestETA(t *testing.T) {
	pickup := places.LatLng{Lat: 18.53, Lng: 73.845}
	drop := places.LatLng{Lat: 18.53, Lng: 74.045}
	line := []places.LatLng{pickup, {Lat: 18.53, Lng: 73.945}, drop}
	in := etaInput{distanceM: 21000, durationS: 2100, polyline: places.EncodePolyline(line), pickup: pickup, drop: drop} // 10 m/s

	in.phase = rides.PhaseHeading
	at := places.LatLng{Lat: 18.54, Lng: 73.845}
	s, to := eta(in, at)
	want := int(math.Round(places.DistanceM(at, pickup) * roadFactor / 10))
	if s == nil || *to != "pickup" || *s != want {
		t.Fatalf("heading eta %v %v want %d", s, to, want)
	}

	in.phase = rides.PhaseInProgress
	mid := places.LatLng{Lat: 18.531, Lng: 73.945} // beside the middle vertex: half the line left
	s, to = eta(in, mid)
	half := places.DistanceM(line[1], drop)
	if s == nil || *to != "drop" || math.Abs(float64(*s)-half/10) > 5 {
		t.Fatalf("in_progress eta %v %v want ~%.0f", s, to, half/10)
	}

	in.phase = rides.PhaseNotStarted
	if s, to := eta(in, at); s != nil || to != nil {
		t.Fatal("eta outside heading/in_progress")
	}
	in.phase, in.durationS = rides.PhaseHeading, 0
	if s, _ := eta(in, at); s != nil {
		t.Fatal("eta with no duration")
	}
	if d := remainingM(nil, pickup, drop); math.Abs(d-places.DistanceM(pickup, drop)*roadFactor) > 1 {
		t.Fatal("no line: straight line fallback")
	}
}

func TestLimiter(t *testing.T) {
	now := time.Unix(1_700_000_000, 0)
	l := newLimiter(12, time.Minute)
	l.now = func() time.Time { return now }
	for i := 0; i < 12; i++ {
		if ok, _ := l.allow("r"); !ok {
			t.Fatalf("hit %d refused", i)
		}
		now = now.Add(time.Second)
	}
	ok, wait := l.allow("r")
	if ok || wait != 48*time.Second {
		t.Fatalf("13th: ok=%v wait=%v", ok, wait)
	}
	if ok, _ := l.allow("other"); !ok {
		t.Fatal("keys share a window")
	}
	now = now.Add(48 * time.Second)
	if ok, _ := l.allow("r"); !ok {
		t.Fatal("slot did not free")
	}
	if err := errRateLimited(1500 * time.Millisecond); err.Error() == "" {
		t.Fatal("no error")
	}
}

func TestKeepPoints(t *testing.T) {
	base := time.Unix(1_700_000_000, 0)
	heading := base.Add(10 * time.Minute)
	latest := &Point{RecordedAt: base.Add(30 * time.Minute)}
	in := []Point{
		{Lat: 1, RecordedAt: base.Add(25 * time.Minute)},
		{Lat: 2, RecordedAt: heading.Add(-30 * time.Second)}, // within clock skew: kept
		{Lat: 3, RecordedAt: heading.Add(-2 * time.Minute)},  // before heading: dropped
		{Lat: 4, RecordedAt: base.Add(19 * time.Minute)},     // >10 min before latest: dropped
		{Lat: 5, RecordedAt: base.Add(21 * time.Minute)},
	}
	got := keepPoints(in, &heading, latest)
	if len(got) != 2 || got[0].Lat != 5 || got[1].Lat != 1 {
		t.Fatalf("with latest: %v", got)
	}
	got = keepPoints(in, &heading, nil)
	if len(got) != 4 || got[0].Lat != 2 || got[3].Lat != 1 {
		t.Fatalf("no latest: %v", got)
	}
}
