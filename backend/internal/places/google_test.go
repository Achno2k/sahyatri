package places

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// fakeGoogle serves one canned response and records the last request.
type fakeGoogle struct {
	status int
	body   string
	delay  time.Duration
	path   string
	header http.Header
	req    map[string]any
}

func (f *fakeGoogle) server(t *testing.T) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.path, f.header = r.URL.Path, r.Header.Clone()
		b, _ := io.ReadAll(r.Body)
		f.req = nil
		_ = json.Unmarshal(b, &f.req)
		time.Sleep(f.delay)
		w.WriteHeader(f.status)
		_, _ = io.WriteString(w, f.body)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func newTestGoogle(srv *httptest.Server, logs io.Writer) *Google {
	g := NewGoogle("secret-key", slog.New(slog.NewTextHandler(logs, nil)))
	g.placesURL, g.routesURL = srv.URL+"/v1", srv.URL+"/routes"
	return g
}

func wantUnavailable(t *testing.T, err error) {
	t.Helper()
	var e *httpx.Error
	if !errors.As(err, &e) || e.Status != http.StatusBadGateway || e.Code != "places_unavailable" {
		t.Fatalf("want 502 places_unavailable, got %v", err)
	}
}

func TestGoogleNearby(t *testing.T) {
	f := &fakeGoogle{status: 200, body: `{"places":[
		{"id":"p1","displayName":{"text":"Indian Oil"},"shortFormattedAddress":"Baner Rd, Pune","location":{"latitude":18.531,"longitude":73.845},"primaryType":"gas_station","types":["gas_station","point_of_interest"]},
		{"id":"p2","displayName":{"text":"Shivajinagar"},"shortFormattedAddress":"Pune","location":{"latitude":18.54,"longitude":73.845},"types":["transit_station","train_station"]},
		{"id":"p3","displayName":{"text":"Stop"},"shortFormattedAddress":"Pune","location":{"latitude":18.53,"longitude":73.846},"primaryType":"transit_station","types":["transit_station"]}]}`}
	var logs strings.Builder
	g := newTestGoogle(f.server(t), &logs)
	at := LatLng{18.53, 73.845}
	got, err := g.Nearby(context.Background(), at, 3000)
	if err != nil {
		t.Fatal(err)
	}
	if f.path != "/v1/places:searchNearby" || f.header.Get("X-Goog-Api-Key") != "secret-key" ||
		!strings.Contains(f.header.Get("X-Goog-FieldMask"), "places.location") {
		t.Fatalf("request: %s %v", f.path, f.header)
	}
	types, _ := json.Marshal(f.req["includedTypes"])
	circle, _ := json.Marshal(f.req["locationRestriction"])
	if string(types) != `["gas_station","subway_station","train_station","transit_station","bus_station"]` ||
		string(circle) != `{"circle":{"center":{"latitude":18.53,"longitude":73.845},"radius":3000}}` ||
		f.req["rankPreference"] != "DISTANCE" {
		t.Fatalf("body: %v", f.req)
	}
	if len(got) != 3 || got[0].PlaceID != "p1" || got[0].Kind != KindPetrolPump || got[0].Address != "Baner Rd, Pune" ||
		got[1].Kind != KindRailwayStation || got[2].Kind != KindOther || got[0].DistanceM < 100 || got[0].DistanceM > 120 {
		t.Fatalf("mapped: %+v", got)
	}

	// The service keeps the radius and orders nearest first.
	s := NewService(g, nil)
	in, _ := s.Nearby(context.Background(), at, 1000)
	if len(in) != 2 || in[0].PlaceID != "p3" || in[1].PlaceID != "p1" {
		t.Fatalf("service filter/sort: %+v", in)
	}
	if strings.Contains(logs.String(), "secret-key") {
		t.Fatal("key logged")
	}
}

func TestGoogleRoutes(t *testing.T) {
	f := &fakeGoogle{status: 200, body: `{"routes":[
		{"distanceMeters":148000,"duration":"9000s","description":"Mumbai - Pune Expy","polyline":{"encodedPolyline":"abc"},"travelAdvisory":{"tollInfo":{"estimatedPrice":[{"currencyCode":"INR","units":"320"}]}}},
		{"distanceMeters":160000,"duration":"10800s","description":"","polyline":{"encodedPolyline":"def"},"travelAdvisory":{}},
		{"distanceMeters":170000,"duration":"11000s","description":"NH48","polyline":{"encodedPolyline":"ghi"}}]}`}
	g := newTestGoogle(f.server(t), io.Discard)
	got, err := g.Routes(context.Background(), LatLng{18.52, 73.85}, LatLng{19.07, 72.87})
	if err != nil {
		t.Fatal(err)
	}
	extra, _ := json.Marshal(f.req["extraComputations"])
	if f.path != "/routes" || f.header.Get("X-Goog-Api-Key") != "secret-key" || f.req["computeAlternativeRoutes"] != true ||
		string(extra) != `["TOLLS"]` || f.req["travelMode"] != "DRIVE" ||
		!strings.Contains(f.header.Get("X-Goog-FieldMask"), "routes.travelAdvisory.tollInfo") ||
		!strings.Contains(f.header.Get("X-Goog-FieldMask"), "routes.polyline.encodedPolyline") {
		t.Fatalf("request: %v %v", f.header, f.req)
	}
	if len(got) != 3 || got[0].DistanceM != 148000 || got[0].DurationS != 9000 || got[0].Summary != "via Mumbai - Pune Expy" ||
		!*got[0].HasTolls || *got[1].HasTolls || got[1].Summary != "Route 2" || got[2].Polyline != "ghi" {
		t.Fatalf("mapped: %+v", got)
	}
	one, err := g.Route(context.Background(), LatLng{18.52, 73.85}, LatLng{19.07, 72.87})
	if err != nil || one.Polyline != "abc" || one.DistanceM != 148000 {
		t.Fatalf("single route: %+v %v", one, err)
	}

	f.body = `{}` // no drivable route
	_, err = g.Routes(context.Background(), LatLng{18.52, 73.85}, LatLng{19.07, 72.87})
	wantUnavailable(t, err)
}

func TestGoogleAutocomplete(t *testing.T) {
	f := &fakeGoogle{status: 200, body: `{"places":[{"displayName":{"text":"Pune"},"formattedAddress":"Pune, Maharashtra, India","location":{"latitude":18.52,"longitude":73.85}}]}`}
	g := newTestGoogle(f.server(t), io.Discard)
	got, err := g.Autocomplete(context.Background(), "pun")
	if err != nil || len(got) != 1 || got[0].Name != "Pune" || got[0].Description != "Pune, Maharashtra, India" || got[0].Lat != 18.52 {
		t.Fatalf("autocomplete: %+v %v", got, err)
	}
	if f.path != "/v1/places:searchText" || f.req["textQuery"] != "pun" {
		t.Fatalf("request: %s %v", f.path, f.req)
	}
}

func TestGoogleErrors(t *testing.T) {
	for name, f := range map[string]*fakeGoogle{
		"403":      {status: 403, body: `{"error":{"message":"API key not valid"}}`},
		"500":      {status: 500, body: `oops`},
		"bad json": {status: 200, body: `{"places":`},
		"timeout":  {status: 200, body: `{}`, delay: 300 * time.Millisecond},
	} {
		var logs strings.Builder
		g := newTestGoogle(f.server(t), &logs)
		g.client.Timeout = 100 * time.Millisecond
		_, err := g.Nearby(context.Background(), LatLng{18.53, 73.845}, 3000)
		wantUnavailable(t, err)
		_, err = g.Routes(context.Background(), LatLng{18.52, 73.85}, LatLng{19.07, 72.87})
		wantUnavailable(t, err)
		if strings.Contains(logs.String(), "secret-key") {
			t.Fatalf("%s: key logged: %s", name, logs.String())
		}
	}
}
