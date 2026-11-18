package rides

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
)

func TestFeePaise(t *testing.T) {
	for d, want := range map[int]int{0: 900, 99_999: 900, 100_000: 1900, 300_000: 1900, 300_001: 2900, 2_000_000: 2900} {
		if got := FeePaise(d); got != want {
			t.Errorf("FeePaise(%d) = %d, want %d", d, got, want)
		}
	}
}

func TestBookable(t *testing.T) {
	dep := time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	inst, appr := dbq.BookingModeInstant, dbq.BookingModeApproval
	if got := BookableUntil(inst, dep); !got.Equal(dep) {
		t.Errorf("instant until %v", got)
	}
	if got := BookableUntil(appr, dep); !got.Equal(dep.Add(-5 * time.Hour)) {
		t.Errorf("approval until %v", got)
	}
	sched := dbq.RideStatusScheduled
	for _, c := range []struct {
		status dbq.RideStatus
		mode   dbq.BookingMode
		now    time.Time
		want   bool
	}{
		{sched, inst, dep.Add(-time.Second), true},
		{sched, inst, dep, false},
		{sched, appr, dep.Add(-5*time.Hour - time.Second), true},
		{sched, appr, dep.Add(-5 * time.Hour), false},
		{dbq.RideStatusCancelled, inst, dep.Add(-time.Hour), false},
		{dbq.RideStatusInProgress, inst, dep.Add(-time.Hour), false},
	} {
		if got := Bookable(c.status, c.mode, dep, c.now); got != c.want {
			t.Errorf("Bookable(%s, %s, %v) = %v", c.status, c.mode, c.now, got)
		}
	}
	row := SummaryRow{DepartAt: dep, Status: sched, BookingMode: appr, SeatsLeft: 1}
	if s := ToSummary(row, "", false, dep.Add(-6*time.Hour)); !s.BookingOpen || !s.BookableUntil.Equal(dep.Add(-5*time.Hour)) {
		t.Errorf("open summary %+v", s)
	}
	row.SeatsLeft = 0
	if s := ToSummary(row, "", false, dep.Add(-6*time.Hour)); s.BookingOpen {
		t.Error("full ride is open")
	}
}

func newUser(t *testing.T, pool *pgxpool.Pool, onboarded bool) uuid.UUID {
	t.Helper()
	id := uuid.Must(uuid.NewV7())
	var gender any = "female"
	if !onboarded {
		gender = nil
	}
	phone := fmt.Sprintf("+91%010d", time.Now().UnixNano()%1e10)
	must(t, exec(pool, `INSERT INTO users (id, phone, phone_verified_at, name, gender) VALUES ($1, $2, now(), 'Asha', $3)`, id, phone, gender))
	return id
}

func newVehicle(t *testing.T, pool *pgxpool.Pool, owner uuid.UUID, seats int) uuid.UUID {
	t.Helper()
	id := uuid.Must(uuid.NewV7())
	must(t, exec(pool, `INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'Maruti', 'Swift', 'White', 'MH12AB1234', $3)`, id, owner, seats))
	return id
}

func exec(pool *pgxpool.Pool, sql string, args ...any) error {
	_, err := pool.Exec(context.Background(), sql, args...)
	return err
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

// wantErr checks an API error code, and the field for validation errors.
func wantErr(t *testing.T, err error, code, field string) {
	t.Helper()
	var e *httpx.Error
	if !errors.As(err, &e) || e.Code != code || field != "" && e.Fields[field] == "" {
		t.Fatalf("want %s on %q, got %v (%+v)", code, field, err, e)
	}
}

func pt(name string, lat, lng float64) PointIn { return PointIn{Name: name, Lat: &lat, Lng: &lng} }
func price(n int) *int                         { return &n }

var (
	pune   = pt("Pune", 18.5204, 73.8567)
	mumbai = pt("Mumbai", 19.0760, 72.8777)
)

// setup runs with the booking fee on (phase 1 expectations); fee-off tests build their own service.
func setup(t *testing.T) (*pgxpool.Pool, Service) {
	pool := testdb.New(t)
	return pool, NewService(NewRepo(pool), placesSvc(pool), "https://cdn.test", true)
}

func placesSvc(pool *pgxpool.Pool) places.Service {
	return places.NewService(places.NewDev(places.NewDevRepo()), places.NewQuoteRepo(pool))
}

func mp(name string, lat, lng float64) *MeetingPointIn {
	addr := name + " road"
	return &MeetingPointIn{Name: name, Address: &addr, Lat: &lat, Lng: &lng}
}

// routed fills pickup and drop (default: on the origin and destination) and a fresh route_id for user.
func routed(t *testing.T, pool *pgxpool.Pool, user uuid.UUID, in CreateRequest) CreateRequest {
	t.Helper()
	if in.Pickup == nil {
		in.Pickup = mp("Pickup "+in.Origin.Name, *in.Origin.Lat, *in.Origin.Lng)
	}
	if in.Drop == nil {
		in.Drop = mp("Drop "+in.Destination.Name, *in.Destination.Lat, *in.Destination.Lng)
	}
	opts, err := placesSvc(pool).RouteOptions(context.Background(), user, in.Pickup.latLng(), in.Drop.latLng())
	must(t, err)
	in.RouteID = opts[0].RouteID
	return in
}

func TestPublish(t *testing.T) {
	pool, s := setup(t)
	ctx := context.Background()
	driver := newUser(t, pool, true)
	other := newUser(t, pool, true)
	car := newVehicle(t, pool, driver, 4)
	depart := time.Now().Add(48 * time.Hour).Truncate(time.Second)
	in := routed(t, pool, driver, CreateRequest{VehicleID: car, Origin: pune, Destination: mumbai, DepartAt: depart, SeatsTotal: 3,
		PricePaise: price(50000), BookingMode: "instant", Stops: []StopIn{{PointIn: pt("Lonavala", 18.7546, 73.4062)}}})
	must(t, in.Validate())

	ride, err := s.Create(ctx, driver, in)
	must(t, err)
	if ride.FeePaise != 1900 || ride.SeatsLeft != 3 || ride.SeatsTotal != 3 || !ride.IsDriver || ride.Vehicle.Plate == nil ||
		len(ride.Stops) != 1 || ride.Stops[0].Name != "Lonavala" || ride.DistanceM < 150_000 || ride.RoutePolyline == "" ||
		ride.Status != "scheduled" || ride.HasLiveBookings || ride.MyBooking != nil || ride.Origin != pune.point() ||
		ride.CreatedAt.Location() != time.UTC || ride.DepartAt.Location() != time.UTC {
		t.Fatalf("ride: %+v", ride)
	}
	if !ride.BookingOpen || !ride.BookableUntil.Equal(depart) || ride.BookableUntil.Location() != time.UTC {
		t.Fatalf("bookable: %v until %v", ride.BookingOpen, ride.BookableUntil)
	}
	if !ride.ArriveAt.Equal(depart.Add(time.Duration(ride.DurationS) * time.Second)) {
		t.Fatalf("arrive_at %v", ride.ArriveAt)
	}

	var runAt time.Time
	var payload []byte
	must(t, pool.QueryRow(ctx, `SELECT run_at, payload FROM jobs WHERE kind = 'complete_ride'`).Scan(&runAt, &payload))
	if want := depart.Add(time.Duration(ride.DurationS)*time.Second + time.Hour); !runAt.Equal(want) {
		t.Fatalf("job run_at %v, want %v", runAt, want)
	}
	var p struct {
		RideID uuid.UUID `json:"ride_id"`
	}
	must(t, json.Unmarshal(payload, &p))
	if p.RideID != ride.ID {
		t.Fatalf("job payload %s", payload)
	}

	seen, err := s.Get(ctx, other, ride.ID)
	must(t, err)
	if seen.IsDriver || seen.Vehicle.Plate != nil {
		t.Fatalf("other user sees %+v", seen)
	}
	_, err = s.Get(ctx, other, uuid.Must(uuid.NewV7()))
	wantErr(t, err, "not_found", "")

	// Rules.
	bad := in
	bad.VehicleID = newVehicle(t, pool, other, 4)
	_, err = s.Create(ctx, driver, bad)
	wantErr(t, err, "validation_error", "vehicle_id")
	bad = in
	bad.VehicleID = uuid.Must(uuid.NewV7())
	_, err = s.Create(ctx, driver, bad)
	wantErr(t, err, "validation_error", "vehicle_id")
	bad = in
	bad.SeatsTotal = 5
	_, err = s.Create(ctx, driver, bad)
	wantErr(t, err, "validation_error", "seats_total")
	bad = in
	bad.DepartAt = time.Now().Add(-time.Minute)
	_, err = s.Create(ctx, driver, bad)
	wantErr(t, err, "validation_error", "depart_at")
	deleted := newVehicle(t, pool, driver, 4)
	must(t, exec(pool, `UPDATE vehicles SET deleted_at = now() WHERE id = $1`, deleted))
	bad = in
	bad.VehicleID = deleted
	_, err = s.Create(ctx, driver, bad)
	wantErr(t, err, "validation_error", "vehicle_id")

	bad = in
	bad.Destination = pune
	wantErr(t, bad.Validate(), "validation_error", "destination")

	var n int
	must(t, pool.QueryRow(ctx, `SELECT count(*) FROM rides`).Scan(&n))
	if n != 1 {
		t.Fatalf("rejected publishes wrote rides: %d", n)
	}

	onboarded := Onboarded(pool)
	if ok, err := onboarded(ctx, driver); !ok || err != nil {
		t.Fatalf("onboarded driver: %v %v", ok, err)
	}
	if ok, err := onboarded(ctx, newUser(t, pool, false)); ok || err != nil {
		t.Fatalf("not onboarded user: %v %v", ok, err)
	}
}

func TestValidateCreate(t *testing.T) {
	in := CreateRequest{Origin: pt("", 91, 0), Destination: mumbai, SeatsTotal: 7, PricePaise: price(-1), BookingMode: "x",
		Stops: make([]StopIn, 6)}
	var e *httpx.Error
	if !errors.As(in.Validate(), &e) {
		t.Fatal("want validation error")
	}
	for _, f := range []string{"vehicle_id", "origin", "origin.name", "pickup", "drop", "route_id", "depart_at", "seats_total", "price_paise", "booking_mode", "stops"} {
		if e.Fields[f] == "" {
			t.Errorf("no error for %s: %v", f, e.Fields)
		}
	}
}

func TestDecodeRequired(t *testing.T) {
	decode := func(dst any, body string) error {
		r := httptest.NewRequest(http.MethodPost, "/", strings.NewReader(body))
		return httpx.Decode(r, dst)
	}
	ok := `{"vehicle_id":"0190a000-0000-7000-8000-0000000000aa","origin":{"name":"Pune","lat":18.52,"lng":73.85},
		"destination":{"name":"Mumbai","lat":19.07,"lng":72.87},
		"pickup":{"name":"Shivajinagar","address":"FC Road","lat":18.53,"lng":73.85,"note":null},
		"drop":{"name":"Dadar","address":"","lat":19.02,"lng":72.84},
		"route_id":"0190a000-0000-7000-8000-0000000000bb","depart_at":"2030-01-01T00:00:00Z","seats_total":1,
		"price_paise":0,"booking_mode":"instant","stops":[{"name":"Lonavala","lat":18.75,"lng":73.4}]}`
	must(t, decode(&CreateRequest{}, ok))
	for name, c := range map[string]struct{ old, new, field string }{
		"missing lat":      {`"name":"Pune","lat":18.52,`, `"name":"Pune",`, "origin"},
		"null lng":         {`"lat":19.07,"lng":72.87`, `"lat":19.07,"lng":null`, "destination"},
		"stop missing lng": {`"lat":18.75,"lng":73.4`, `"lat":18.75`, "stops"},
		"missing price":    {`"price_paise":0,`, ``, "price_paise"},
		"null price":       {`"price_paise":0`, `"price_paise":null`, "price_paise"},
		"price over int32": {`"price_paise":0`, `"price_paise":4294967296`, "price_paise"},
		"price just over":  {`"price_paise":0`, `"price_paise":2147483648`, "price_paise"},
	} {
		err := decode(&CreateRequest{}, strings.Replace(ok, c.old, c.new, 1))
		var e *httpx.Error
		if !errors.As(err, &e) || e.Fields[c.field] == "" {
			t.Errorf("%s: want error on %s, got %v", name, c.field, err)
		}
	}
	must(t, decode(&CreateRequest{}, strings.Replace(ok, `"price_paise":0`, `"price_paise":2147483647`, 1)))

	// Origin and destination must be at least 10 km apart (QA-02).
	same := strings.Replace(ok, `"lat":19.07,"lng":72.87`, `"lat":18.52,"lng":73.85`, 1)
	wantErr(t, decode(&CreateRequest{}, same), "validation_error", "destination")
	near := strings.Replace(ok, `"lat":19.07,"lng":72.87`, `"lat":18.58,"lng":73.85`, 1) // ~6.7 km
	wantErr(t, decode(&CreateRequest{}, near), "validation_error", "destination")
	far := strings.Replace(ok, `"lat":19.07,"lng":72.87`, `"lat":18.64,"lng":73.85`, 1) // ~13 km
	far = strings.Replace(far, `"lat":19.02,"lng":72.84`, `"lat":18.64,"lng":73.86`, 1) // drop follows the destination
	must(t, decode(&CreateRequest{}, far))

	// PATCH takes no endpoints: strict decoding refuses them.
	wantErr(t, decode(&PatchRequest{}, `{"origin":{"name":"Pune","lat":18.52,"lng":73.85}}`), "validation_error", "origin")
	wantErr(t, decode(&PatchRequest{}, `{"price_paise":1,"destination":{"name":"X","lat":1,"lng":1}}`), "validation_error", "destination")

	wantErr(t, decode(&PatchRequest{}, `{"price_paise":4294967297}`), "validation_error", "price_paise")
	must(t, decode(&PatchRequest{}, `{"price_paise":2147483647}`))
}

func TestPatch(t *testing.T) {
	pool, s := setup(t)
	ctx := context.Background()
	driver := newUser(t, pool, true)
	passenger := newUser(t, pool, true)
	car := newVehicle(t, pool, driver, 4)
	depart := time.Now().Add(48 * time.Hour).Truncate(time.Second)
	ride, err := s.Create(ctx, driver, routed(t, pool, driver, CreateRequest{VehicleID: car, Origin: pune, Destination: mumbai, DepartAt: depart,
		SeatsTotal: 2, PricePaise: price(50000), BookingMode: "instant"}))
	must(t, err)

	patch := func(user uuid.UUID, body string) (Ride, error) {
		var p PatchRequest
		if err := json.Unmarshal([]byte(body), &p); err != nil {
			t.Fatal(err)
		}
		if err := p.Validate(); err != nil {
			return Ride{}, err
		}
		return s.Update(ctx, user, ride.ID, p)
	}

	_, err = patch(driver, `{}`)
	wantErr(t, err, "validation_error", "body")
	_, err = patch(driver, `{"price_paise": null}`)
	wantErr(t, err, "validation_error", "price_paise")
	_, err = patch(passenger, `{"note": "hi"}`)
	wantErr(t, err, "not_found", "")

	// No bookings: anything editable; seats re-checked against the vehicle.
	newDepart := depart.Add(2 * time.Hour)
	got, err := patch(driver, fmt.Sprintf(`{"note": "AC car", "seats_total": 4, "depart_at": %q, "booking_mode": "approval"}`, newDepart.Format(time.RFC3339)))
	must(t, err)
	if got.Note == nil || *got.Note != "AC car" || got.SeatsTotal != 4 || got.SeatsLeft != 4 || !got.DepartAt.Equal(newDepart) || got.BookingMode != "approval" {
		t.Fatalf("patched: %+v", got)
	}
	var jobs int
	must(t, pool.QueryRow(ctx, `SELECT count(*) FROM jobs WHERE kind = 'complete_ride' AND run_at = $1`,
		newDepart.Add(time.Duration(got.DurationS)*time.Second+time.Hour)).Scan(&jobs))
	if jobs != 1 {
		t.Fatalf("no complete_ride job at the new due time")
	}
	_, err = patch(driver, `{"seats_total": 5}`)
	wantErr(t, err, "validation_error", "seats_total")
	bigCar := newVehicle(t, pool, driver, 6)
	must(t, exec(pool, `UPDATE vehicles SET plate = 'KA01XY9999' WHERE id = $1`, bigCar))
	got, err = patch(driver, fmt.Sprintf(`{"vehicle_id": %q, "seats_total": 5}`, bigCar))
	must(t, err)
	if got.Vehicle.Plate == nil || *got.Vehicle.Plate != "KA01XY9999" || got.SeatsTotal != 5 {
		t.Fatalf("vehicle change: %+v", got)
	}
	_, err = patch(driver, fmt.Sprintf(`{"vehicle_id": %q}`, newVehicle(t, pool, passenger, 6)))
	wantErr(t, err, "validation_error", "vehicle_id")

	// Departure-only edits still re-check the vehicle: capacity cut below the ride's seats, then deletion.
	must(t, exec(pool, `UPDATE vehicles SET passenger_seats = 1 WHERE id = $1`, bigCar))
	_, err = patch(driver, fmt.Sprintf(`{"depart_at": %q}`, newDepart.Add(time.Hour).Format(time.RFC3339)))
	wantErr(t, err, "validation_error", "seats_total")
	must(t, exec(pool, `UPDATE vehicles SET passenger_seats = 6, deleted_at = now() WHERE id = $1`, bigCar))
	_, err = patch(driver, `{"price_paise": 1}`)
	wantErr(t, err, "validation_error", "vehicle_id")
	got, err = patch(driver, `{"note": "still editable"}`)
	must(t, err)
	if got.PricePaise != 50000 || !got.DepartAt.Equal(newDepart) {
		t.Fatalf("rejected edits changed the ride: %+v", got)
	}
	must(t, exec(pool, `UPDATE vehicles SET deleted_at = NULL WHERE id = $1`, bigCar))

	// A live booking locks everything but the note.
	bookingID := uuid.Must(uuid.NewV7())
	must(t, exec(pool, `INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
		VALUES ($1, $2, $3, 1, 50000, 1900, 'confirmed', now(), 'k', 'h')`, bookingID, ride.ID, passenger))
	must(t, exec(pool, `UPDATE rides SET seats_left = seats_left - 1 WHERE id = $1`, ride.ID))
	_, err = patch(driver, `{"price_paise": 1}`)
	wantErr(t, err, "ride_locked", "")
	got, err = patch(driver, `{"note": null}`)
	must(t, err)
	if got.Note != nil || !got.HasLiveBookings {
		t.Fatalf("note clear while locked: %+v", got)
	}

	// The confirmed passenger sees the plate and their booking.
	seen, err := s.Get(ctx, passenger, ride.ID)
	must(t, err)
	if seen.Vehicle.Plate == nil || seen.MyBooking == nil || seen.MyBooking.ID != bookingID || seen.MyBooking.Status != "confirmed" {
		t.Fatalf("passenger view: %+v %+v", seen.Vehicle, seen.MyBooking)
	}

	must(t, exec(pool, `UPDATE rides SET status = 'cancelled', cancelled_at = now() WHERE id = $1`, ride.ID))
	_, err = patch(driver, `{"note": "x"}`)
	wantErr(t, err, "invalid_state", "")
}

func TestListMine(t *testing.T) {
	pool, s := setup(t)
	ctx := context.Background()
	driver := newUser(t, pool, true)
	car := newVehicle(t, pool, driver, 4)
	ids := make([]uuid.UUID, 4)
	for i := range ids {
		r, err := s.Create(ctx, driver, routed(t, pool, driver, CreateRequest{VehicleID: car, Origin: pune, Destination: mumbai,
			DepartAt: time.Now().Add(time.Duration(10-i) * time.Hour), SeatsTotal: 1, PricePaise: price(0), BookingMode: "instant"}))
		must(t, err)
		ids[i] = r.ID
	}
	must(t, exec(pool, `UPDATE rides SET status = 'completed' WHERE id = $1`, ids[0]))
	must(t, exec(pool, `UPDATE rides SET status = 'cancelled' WHERE id = $1`, ids[1]))

	up, err := s.ListMine(ctx, driver, "upcoming")
	must(t, err)
	if len(up) != 2 || up[0].ID != ids[3] || up[1].ID != ids[2] || up[0].Vehicle.Plate == nil {
		t.Fatalf("upcoming (soonest first): %+v", up)
	}
	past, _ := s.ListMine(ctx, driver, "past")
	cancelled, _ := s.ListMine(ctx, driver, "cancelled")
	if len(past) != 1 || past[0].ID != ids[0] || len(cancelled) != 1 || cancelled[0].ID != ids[1] {
		t.Fatalf("past %v cancelled %v", past, cancelled)
	}
	// Driver counts: pending_approval count and confirmed seats; other statuses ignored.
	book := func(ride uuid.UUID, status string, seats int) {
		t.Helper()
		must(t, exec(pool, `INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
			VALUES ($1, $2, $3, $4, 0, 0, $5, now(), 'k', 'h')`, uuid.Must(uuid.NewV7()), ride, newUser(t, pool, true), seats, status))
	}
	book(ids[3], "pending_approval", 1)
	book(ids[3], "pending_approval", 2)
	book(ids[3], "confirmed", 2)
	book(ids[3], "confirmed", 1)
	book(ids[3], "awaiting_payment", 1)
	book(ids[3], "cancelled", 3)
	book(ids[2], "declined", 1)
	up, err = s.ListMine(ctx, driver, "upcoming")
	must(t, err)
	if *up[0].PendingRequests != 2 || *up[0].ConfirmedSeats != 3 || *up[1].PendingRequests != 0 || *up[1].ConfirmedSeats != 0 {
		t.Fatalf("counts: %d/%d, %d/%d", *up[0].PendingRequests, *up[0].ConfirmedSeats, *up[1].PendingRequests, *up[1].ConfirmedSeats)
	}
	if r, err := s.Get(ctx, driver, ids[3]); err != nil || *r.PendingRequests != 2 || *r.ConfirmedSeats != 3 {
		t.Fatalf("driver detail: %v %+v", err, r.Summary)
	}
	if r, err := s.Get(ctx, newUser(t, pool, true), ids[3]); err != nil || r.PendingRequests != nil || r.ConfirmedSeats != nil {
		t.Fatalf("non-driver sees counts: %v %+v", err, r.Summary)
	}

	_, err = s.ListMine(ctx, driver, "")
	wantErr(t, err, "validation_error", "tab")
	other, _ := s.ListMine(ctx, newUser(t, pool, true), "upcoming")
	if other == nil || len(other) != 0 {
		t.Fatalf("other driver: %v", other)
	}
}
