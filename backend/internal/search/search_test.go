package search

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

func TestSearchRides(t *testing.T) {
	pool := testdb.New(t)
	ctx := context.Background()
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	driver, searcher, car := uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7())
	exec(`INSERT INTO users (id, phone, phone_verified_at, name, gender) VALUES ($1, '+919800000001', now(), 'Ravi', 'male'), ($2, '+919800000002', now(), 'Meera', 'female')`, driver, searcher)
	exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'Tata', 'Nexon', 'Blue', 'MH14CD5678', 4)`, car, driver)

	ps := places.NewService(places.NewDev(places.NewDevRepo()), places.NewQuoteRepo(pool))
	rs := rides.NewService(rides.NewRepo(pool), ps, "", false)
	pt := func(name string, lat, lng float64) rides.PointIn {
		return rides.PointIn{Name: name, Lat: &lat, Lng: &lng}
	}
	pune, mumbai := pt("Pune", 18.5204, 73.8567), pt("Mumbai", 19.0760, 72.8777)
	price := 0
	// create publishes with exact points on the areas and the first route option.
	create := func(in rides.CreateRequest) (rides.Ride, error) {
		t.Helper()
		addr := "Main road"
		in.Pickup = &rides.MeetingPointIn{Name: "Pickup", Address: &addr, Lat: in.Origin.Lat, Lng: in.Origin.Lng}
		in.Drop = &rides.MeetingPointIn{Name: "Drop", Address: &addr, Lat: in.Destination.Lat, Lng: in.Destination.Lng}
		opts, err := ps.RouteOptions(ctx, driver, places.LatLng{Lat: *in.Origin.Lat, Lng: *in.Origin.Lng},
			places.LatLng{Lat: *in.Destination.Lat, Lng: *in.Destination.Lng})
		if err != nil {
			t.Fatal(err)
		}
		in.RouteID = opts[0].RouteID
		return rs.Create(ctx, driver, in)
	}
	publish := func(at time.Time, from rides.PointIn, seats int) uuid.UUID {
		t.Helper()
		r, err := create(rides.CreateRequest{VehicleID: car, Origin: from, Destination: mumbai, DepartAt: at,
			SeatsTotal: seats, PricePaise: &price, BookingMode: "instant"})
		if err != nil {
			t.Fatal(err)
		}
		return r.ID
	}

	n := time.Now().In(IST).AddDate(0, 0, 5)
	day := time.Date(n.Year(), n.Month(), n.Day(), 0, 0, 0, 0, IST)
	near := pt("Near Pune", *pune.Lat+0.09, *pune.Lng) // ~10 km
	far := pt("Far", *pune.Lat+0.18, *pune.Lng)        // ~20 km

	first := publish(day, pune, 3)                              // 00:00 IST: inside
	last := publish(day.Add(24*time.Hour-time.Minute), pune, 3) // 23:59 IST: inside
	publish(day.Add(24*time.Hour), pune, 3)                     // next day 00:00 IST
	publish(day.Add(-time.Minute), pune, 3)                     // previous day 23:59 IST
	nearID := publish(day.Add(10*time.Hour), near, 3)           // within 15 km
	publish(day.Add(11*time.Hour), far, 3)                      // outside 15 km
	oneSeat := publish(day.Add(12*time.Hour), pune, 1)          // too few seats for 2
	cancelled := publish(day.Add(13*time.Hour), pune, 3)        // not scheduled
	exec(`UPDATE rides SET status = 'cancelled' WHERE id = $1`, cancelled)
	// Destination ~20 km off.
	if _, err := create(rides.CreateRequest{VehicleID: car, Origin: pune, DepartAt: day.Add(14 * time.Hour),
		Destination: pt("Far", *mumbai.Lat+0.18, *mumbai.Lng), SeatsTotal: 3, PricePaise: &price, BookingMode: "instant"}); err != nil {
		t.Fatal(err)
	}

	s := NewService(NewRepo(pool), "")
	q := Query{From: places.LatLng{Lat: *pune.Lat, Lng: *pune.Lng}, To: places.LatLng{Lat: *mumbai.Lat, Lng: *mumbai.Lng}, Date: day, Seats: 2, Limit: 20}
	ids := func(p Page) []uuid.UUID {
		out := []uuid.UUID{}
		for _, r := range p.Items {
			out = append(out, r.ID)
		}
		return out
	}
	eq := func(name string, got, want []uuid.UUID) {
		t.Helper()
		if len(got) != len(want) {
			t.Fatalf("%s: got %v, want %v", name, got, want)
		}
		for i := range got {
			if got[i] != want[i] {
				t.Fatalf("%s: got %v, want %v", name, got, want)
			}
		}
	}

	page, err := s.Rides(ctx, searcher, q)
	if err != nil {
		t.Fatal(err)
	}
	eq("seats 2", ids(page), []uuid.UUID{first, nearID, last})
	if page.NextCursor != nil || page.Items[0].Vehicle.Plate != nil || page.Items[0].Driver.Name != "Ravi" ||
		!page.Items[0].BookingOpen || !page.Items[0].BookableUntil.Equal(day) || page.Items[0].PendingRequests != nil {
		t.Fatalf("page: %+v", page)
	}

	// Search shows the area only: no exact pickup/drop anywhere in the JSON; trip_phase is derived.
	if js, _ := json.Marshal(page); strings.Contains(string(js), `"pickup"`) || strings.Contains(string(js), `"drop"`) ||
		strings.Contains(string(js), "Main road") || page.Items[0].TripPhase != "not_started" {
		t.Fatalf("search leaks points or lacks trip_phase: %s", js)
	}
	exec(`UPDATE rides SET heading_at = now() WHERE id = $1`, first)
	page, _ = s.Rides(ctx, searcher, q)
	if page.Items[0].ID != first || page.Items[0].TripPhase != "heading" {
		t.Fatalf("heading phase: %+v", page.Items[0])
	}

	q.Seats = 1
	page, _ = s.Rides(ctx, searcher, q)
	eq("seats 1", ids(page), []uuid.UUID{first, nearID, oneSeat, last})

	// Keyset pages of 2.
	q.Limit = 2
	p1, _ := s.Rides(ctx, searcher, q)
	if p1.NextCursor == nil {
		t.Fatal("no next cursor")
	}
	eq("page 1", ids(p1), []uuid.UUID{first, nearID})
	q.Cursor = *p1.NextCursor
	p2, _ := s.Rides(ctx, searcher, q)
	eq("page 2", ids(p2), []uuid.UUID{oneSeat, last})
	if p2.NextCursor != nil {
		t.Fatal("cursor after the last row")
	}
	// Two rides at the same instant page by id.
	q.Cursor, q.Limit = "", 1
	twin := publish(day, pune, 3)
	var got []uuid.UUID
	for {
		p, err := s.Rides(ctx, searcher, q)
		if err != nil {
			t.Fatal(err)
		}
		got = append(got, ids(p)...)
		if p.NextCursor == nil {
			break
		}
		q.Cursor = *p.NextCursor
	}
	eq("limit 1 walk", got, []uuid.UUID{first, twin, nearID, oneSeat, last})

	// The driver sees the plate on their own rides.
	q.Cursor, q.Limit = "", 20
	own, _ := s.Rides(ctx, driver, q)
	if own.Items[0].Vehicle.Plate == nil {
		t.Fatal("driver should see own plate")
	}

	// Departed rides are hidden even within the day.
	exec(`UPDATE rides SET depart_at = now() - interval '1 minute' WHERE id = $1`, first)
	today := time.Now().In(IST)
	q.Date = time.Date(today.Year(), today.Month(), today.Day(), 0, 0, 0, 0, IST)
	page, _ = s.Rides(ctx, searcher, q)
	for _, r := range page.Items {
		if r.ID == first {
			t.Fatal("departed ride returned")
		}
	}

	q.Cursor = "not-a-cursor"
	_, err = s.Rides(ctx, searcher, q)
	var e *httpx.Error
	if !errors.As(err, &e) || e.Fields["cursor"] == "" {
		t.Fatalf("bad cursor: %v", err)
	}
}
