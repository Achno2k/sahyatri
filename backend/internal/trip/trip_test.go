package trip_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/chat"
	"github.com/Achno2k/sahyatri/backend/internal/notifications"
	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
	"github.com/Achno2k/sahyatri/backend/internal/trip"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

type env struct {
	t      *testing.T
	pool   *pgxpool.Pool
	srv    *httptest.Server
	tokens *authn.Tokens
	worker *jobs.Worker
	svc    trip.Service
	n      int
}

func newEnv(t *testing.T) *env {
	pool := testdb.New(t)
	log := slog.New(slog.DiscardHandler)
	tokens := authn.NewTokens("test-secret-test-secret-test-secret!")
	hub := chat.NewHub()
	photos := users.Photos{BaseURL: "https://cdn.test"}
	worker := jobs.NewWorker(pool, log)
	notifications.Register(worker, notifications.NewService(notifications.NewRepo(pool), notifications.LogSender{Log: log}))
	placesSvc := places.NewService(places.NewDev(places.NewDevRepo()), places.NewQuoteRepo(pool))
	ridesSvc := rides.NewService(rides.NewRepo(pool), placesSvc, "", false)
	chatSvc := chat.NewService(chat.NewRepo(pool), hub, photos)
	tripRepo := trip.NewRepo(pool)
	svc := trip.NewService(tripRepo, ridesSvc, chatSvc, hub, photos)
	trip.Register(worker, svc)
	r := chi.NewRouter()
	r.Route("/v1", func(v1 chi.Router) {
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			chat.Mount(v1, authed, chatSvc, hub, tokens, users.OnboardedFunc(pool))
			trip.Mount(authed, svc)
		})
	})
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return &env{t: t, pool: pool, srv: srv, tokens: tokens, worker: worker, svc: svc}
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(context.Background(), sql, args...); err != nil {
		e.t.Fatal(err)
	}
}

func (e *env) count(sql string, args ...any) int {
	e.t.Helper()
	var n int
	if err := e.pool.QueryRow(context.Background(), sql, args...).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

func (e *env) user() (uuid.UUID, string) {
	e.t.Helper()
	e.n++
	id := uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO users (id, phone, phone_verified_at, name, gender) VALUES ($1, $2, now(), $3, 'male')`,
		id, fmt.Sprintf("+9191000000%02d", e.n), fmt.Sprintf("U%d", e.n))
	tok, _, err := e.tokens.Issue(id, uuid.Must(uuid.NewV7()))
	if err != nil {
		e.t.Fatal(err)
	}
	return id, tok
}

// Route Pune pickup (18.53, 73.845) -> Mumbai drop (19.019, 72.843), 150 km in 3 h.
var line = []places.LatLng{{Lat: 18.53, Lng: 73.845}, {Lat: 18.75, Lng: 73.40}, {Lat: 19.019, Lng: 72.843}}

// ride inserts a scheduled ride departing in departIn with pickup and drop points.
func (e *env) ride(driver uuid.UUID, departIn time.Duration) uuid.UUID {
	e.t.Helper()
	vid, rid := uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'M', 'S', 'W', 'MH12', 4)`, vid, driver)
	e.exec(`INSERT INTO rides (id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
		origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
		seats_total, seats_left, price_paise, fee_paise, booking_mode,
		pickup_name, pickup_address, pickup_point, drop_name, drop_address, drop_point)
		VALUES ($1, $2, $3, 'M','S','W','MH12','Pune', 'POINT(73.8567 18.5204)', 'Mumbai', 'POINT(72.8777 19.076)', $4, 150000, 10800, $5,
		4, 4, 50000, 0, 'instant', 'HP Pump', 'FC Road', 'POINT(73.845 18.53)', 'Dadar', 'Dadar East', 'POINT(72.843 19.019)')`,
		rid, driver, vid, time.Now().Add(departIn), places.EncodePolyline(line))
	return rid
}

func (e *env) booking(ride, pass uuid.UUID, status string) uuid.UUID {
	e.t.Helper()
	id := uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, idempotency_key, request_hash)
		VALUES ($1, $2, $3, 1, 0, 0, $4, $5, 'h')`, id, ride, pass, status, id.String())
	return id
}

type resp struct {
	code int
	hdr  http.Header
	body map[string]any
}

func (e *env) do(method, path, token string, body any) resp {
	e.t.Helper()
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req, _ := http.NewRequest(method, e.srv.URL+path, &buf)
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer res.Body.Close()
	out := resp{code: res.StatusCode, hdr: res.Header}
	_ = json.NewDecoder(res.Body).Decode(&out.body)
	return out
}

func (e *env) want(r resp, code int, errCode string) {
	e.t.Helper()
	if r.code != code {
		e.t.Fatalf("status %d, want %d: %v", r.code, code, r.body)
	}
	if errCode != "" {
		if got := r.body["error"].(map[string]any)["code"]; got != errCode {
			e.t.Fatalf("error code %v, want %s", got, errCode)
		}
	}
}

func pt(lat, lng float64, at time.Time) map[string]any {
	return map[string]any{"lat": lat, "lng": lng, "accuracy_m": 8, "speed_mps": 11.5, "heading_deg": 270, "recorded_at": at.UTC().Format(time.RFC3339Nano)}
}

func pts(p ...map[string]any) map[string]any { return map[string]any{"points": p} }

// socket collects frame types per user.
type socket struct {
	mu     sync.Mutex
	frames []map[string]any
}

func (e *env) listen(tok string) *socket {
	e.t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	ws, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(e.srv.URL, "http")+"/v1/ws?access_token="+tok, nil)
	if err != nil {
		e.t.Fatal(err)
	}
	s := &socket{}
	go func() {
		for {
			_, data, err := ws.Read(ctx)
			if err != nil {
				return
			}
			var f map[string]any
			_ = json.Unmarshal(data, &f)
			s.mu.Lock()
			s.frames = append(s.frames, f)
			s.mu.Unlock()
		}
	}()
	e.t.Cleanup(func() { cancel(); ws.CloseNow() })
	return s
}

func (s *socket) of(typ string) []map[string]any {
	time.Sleep(100 * time.Millisecond)
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []map[string]any
	for _, f := range s.frames {
		if f["type"] == typ {
			out = append(out, f)
		}
	}
	return out
}

func TestTripFlow(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user()
	pass, pTok := e.user()
	pend, nTok := e.user()
	_, oTok := e.user()
	early := e.ride(driver, 48*time.Hour)
	ride := e.ride(driver, 20*time.Minute)
	b := e.booking(ride, pass, "confirmed")
	pb := e.booking(ride, pend, "pending_approval")
	rp := "/v1/rides/" + ride.String()
	bp := "/v1/bookings/" + b.String()
	now := time.Now()

	// Heading (req 16).
	e.want(e.do("POST", "/v1/rides/"+early.String()+"/heading", dTok, nil), 409, "too_early")
	e.want(e.do("POST", rp+"/heading", oTok, nil), 404, "not_found")
	e.want(e.do("POST", rp+"/heading", pTok, nil), 404, "not_found")
	e.want(e.do("POST", rp+"/location", dTok, pts(pt(18.53, 73.845, now))), 409, "tracking_off")
	e.want(e.do("POST", bp+"/location", pTok, pt(18.53, 73.845, now)), 409, "tracking_off")
	e.want(e.do("GET", rp+"/live", pTok, nil), 200, "") // confirmed passenger sees not_started

	wsD, wsP, wsN, wsO := e.listen(dTok), e.listen(pTok), e.listen(nTok), e.listen(oTok)
	time.Sleep(50 * time.Millisecond)
	h := e.do("POST", rp+"/heading", dTok, nil)
	e.want(h, 200, "")
	if h.body["trip_phase"] != "heading" || h.body["heading_at"] == nil || h.body["status"] != "scheduled" {
		t.Fatalf("heading ride %v", h.body)
	}
	e.want(e.do("POST", rp+"/heading", dTok, nil), 200, "")
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = 'send_push' AND payload->>'user_id' = $1`, pass.String()); n != 1 {
		t.Fatalf("heading pushes to passenger: %d", n)
	}
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = 'send_push' AND payload->>'user_id' = $1`, pend.String()); n != 0 {
		t.Fatalf("pending passenger got a heading push")
	}
	if len(wsP.of("ride_trip")) != 1 || len(wsD.of("ride_trip")) != 1 || len(wsN.of("ride_trip")) != 0 || len(wsO.of("ride_trip")) != 0 {
		t.Fatal("ride_trip fan-out wrong")
	}
	// Move heading_at back so points can be placed precisely.
	e.exec(`UPDATE rides SET heading_at = now() - interval '10 minutes' WHERE id = $1`, ride)
	now = time.Now()

	// Driver location (req 17).
	e.want(e.do("POST", rp+"/location", pTok, pts(pt(18.53, 73.845, now))), 404, "not_found")
	e.want(e.do("POST", rp+"/location", oTok, pts(pt(18.53, 73.845, now))), 404, "not_found")
	for _, bad := range []map[string]any{pt(95, 73, now), pt(18, 190, now), pt(0, 0, now), pt(18.5, 73.8, now.Add(2*time.Minute))} {
		e.want(e.do("POST", rp+"/location", dTok, pts(bad)), 422, "validation_error")
	}
	e.want(e.do("POST", rp+"/location", dTok, pts()), 422, "validation_error")
	many := make([]map[string]any, 21)
	for i := range many {
		many[i] = pt(18.53, 73.845, now)
	}
	e.want(e.do("POST", rp+"/location", dTok, pts(many...)), 422, "validation_error")

	// 12 min before (before heading_at - skew): dropped. 9:00, 8:50 (thinned), 8:20, 0:00 kept; out of order on purpose.
	r := e.do("POST", rp+"/location", dTok, pts(
		pt(18.60, 73.70, now),
		pt(18.531, 73.844, now.Add(-12*time.Minute)),
		pt(18.532, 73.843, now.Add(-9*time.Minute)),
		pt(18.533, 73.842, now.Add(-8*time.Minute-50*time.Second)),
		pt(18.534, 73.841, now.Add(-8*time.Minute-20*time.Second)),
	))
	e.want(r, 200, "")
	if r.body["accepted"] != 4.0 {
		t.Fatalf("accepted %v, want 4", r.body["accepted"])
	}
	if n := e.count(`SELECT count(*) FROM ride_trail WHERE ride_id = $1`, ride); n != 3 {
		t.Fatalf("trail rows %d, want 3 (thinned to 30 s)", n)
	}
	var lat float64
	_ = e.pool.QueryRow(context.Background(), `SELECT ST_Y(point::geometry) FROM ride_live WHERE ride_id = $1`, ride).Scan(&lat)
	if lat != 18.60 {
		t.Fatalf("latest point lat %v, want the newest 18.60", lat)
	}
	// More than 10 min older than the latest: dropped; older but recent: accepted, latest unchanged.
	r = e.do("POST", rp+"/location", dTok, pts(pt(18.535, 73.84, now.Add(-11*time.Minute+30*time.Second)), pt(18.536, 73.84, now.Add(-time.Minute))))
	if r.body["accepted"] != 1.0 {
		t.Fatalf("stale batch accepted %v, want 1", r.body["accepted"])
	}
	_ = e.pool.QueryRow(context.Background(), `SELECT ST_Y(point::geometry) FROM ride_live WHERE ride_id = $1`, ride).Scan(&lat)
	if lat != 18.60 {
		t.Fatal("an older point replaced the latest")
	}
	// WS ride_location (req 18): driver and confirmed passenger only.
	locs := wsP.of("ride_location")
	if len(locs) != 1 || len(wsD.of("ride_location")) != 1 || len(wsN.of("ride_location")) != 0 || len(wsO.of("ride_location")) != 0 {
		t.Fatalf("ride_location fan-out: p=%d", len(locs))
	}
	if locs[0]["eta_to"] != "pickup" || locs[0]["eta_s"] == nil || locs[0]["point"].(map[string]any)["lat"] != 18.60 {
		t.Fatalf("ride_location frame %v", locs[0])
	}

	// Live (req 19).
	e.want(e.do("GET", rp+"/live", oTok, nil), 404, "not_found")
	e.want(e.do("GET", rp+"/live", nTok, nil), 404, "not_found")
	e.want(e.do("GET", "/v1/rides/"+uuid.NewString()+"/live", dTok, nil), 404, "not_found")

	// Passenger location (req 20).
	e.want(e.do("POST", bp+"/location", oTok, pt(18.5301, 73.8451, now)), 404, "not_found")
	e.want(e.do("POST", bp+"/location", dTok, pt(18.5301, 73.8451, now)), 404, "not_found")
	e.want(e.do("POST", "/v1/bookings/"+pb.String()+"/location", nTok, pt(18.5301, 73.8451, now)), 409, "tracking_off")
	e.want(e.do("POST", bp+"/location", pTok, pt(0, 0, now)), 422, "validation_error")
	e.want(e.do("POST", bp+"/location", pTok, pt(18.5301, 73.8451, now)), 204, "")
	if len(wsD.of("passenger_location")) != 1 || len(wsP.of("passenger_location")) != 0 || len(wsN.of("passenger_location")) != 0 {
		t.Fatal("passenger_location must go to the driver only")
	}

	live := e.do("GET", rp+"/live", dTok, nil)
	e.want(live, 200, "")
	ps := live.body["passengers"].([]any)
	if live.body["trip_phase"] != "heading" || live.body["eta_to"] != "pickup" || live.body["eta_s"] == nil ||
		live.body["pickup"].(map[string]any)["name"] != "HP Pump" || len(ps) != 1 {
		t.Fatalf("driver live %v", live.body)
	}
	p0 := ps[0].(map[string]any)
	if p0["booking_id"] != b.String() || p0["point"].(map[string]any)["lat"] != 18.5301 {
		t.Fatalf("live passenger %v", p0)
	}
	pl := e.do("GET", rp+"/live", pTok, nil)
	if pl.code != 200 || len(pl.body["passengers"].([]any)) != 0 || pl.body["latest_point"] == nil {
		t.Fatalf("passenger live %v", pl.body)
	}

	// Signal (req 21).
	sp := bp + "/signal"
	e.want(e.do("POST", sp, pTok, map[string]string{"kind": "nope", "client_msg_id": "s1"}), 422, "validation_error")
	e.want(e.do("POST", sp, oTok, map[string]string{"kind": "here", "client_msg_id": "s1"}), 404, "not_found")
	e.want(e.do("POST", "/v1/bookings/"+pb.String()+"/signal", nTok, map[string]string{"kind": "here", "client_msg_id": "s1"}), 409, "invalid_state")
	s1 := e.do("POST", sp, pTok, map[string]string{"kind": "here", "client_msg_id": "s1"})
	e.want(s1, 201, "")
	if s1.body["body"] != "I'm here" || s1.body["sender_id"] != pass.String() {
		t.Fatalf("signal %v", s1.body)
	}
	s2 := e.do("POST", sp, pTok, map[string]string{"kind": "here", "client_msg_id": "s1"})
	e.want(s2, 200, "")
	if s2.body["id"] != s1.body["id"] {
		t.Fatal("repeat signal stored a new message")
	}
	if e.do("POST", sp, pTok, map[string]string{"kind": "late", "client_msg_id": "s2"}).body["body"] != "Running late" {
		t.Fatal("late signal body")
	}
	if len(wsD.of("message")) != 2 {
		t.Fatal("driver should get both signal messages")
	}
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = 'send_push' AND payload->>'user_id' = $1`, driver.String()); n != 2 {
		t.Fatalf("signal pushes to driver: %d", n)
	}

	// In progress: heading 409, driver tracking on, passenger tracking off, passenger points hidden.
	e.exec(`UPDATE rides SET status = 'in_progress', started_at = now() WHERE id = $1`, ride)
	e.want(e.do("POST", rp+"/heading", dTok, nil), 409, "invalid_state")
	r = e.do("POST", rp+"/location", dTok, pts(pt(18.70, 73.50, time.Now())))
	e.want(r, 200, "")
	if r.body["accepted"] != 1.0 {
		t.Fatalf("in_progress accepted %v", r.body["accepted"])
	}
	e.want(e.do("POST", bp+"/location", pTok, pt(18.5301, 73.8451, time.Now())), 409, "tracking_off")
	e.want(e.do("POST", sp, pTok, map[string]string{"kind": "late", "client_msg_id": "s3"}), 409, "invalid_state")
	// A repeat of a signal that was stored still returns it (200) after the ride moved on.
	if r := e.do("POST", sp, pTok, map[string]string{"kind": "here", "client_msg_id": "s1"}); r.code != 200 || r.body["id"] != s1.body["id"] {
		t.Fatalf("repeat signal after start: %d %v", r.code, r.body)
	}
	e.want(e.do("POST", sp, oTok, map[string]string{"kind": "here", "client_msg_id": "s1"}), 404, "not_found")
	live = e.do("GET", rp+"/live", dTok, nil)
	if live.body["eta_to"] != "drop" || live.body["eta_s"] == nil || live.body["passengers"].([]any)[0].(map[string]any)["point"] != nil {
		t.Fatalf("in_progress live %v", live.body)
	}

	// Completed: tracking off, completed passenger still sees the snapshot.
	e.exec(`UPDATE rides SET status = 'completed', completed_at = now() WHERE id = $1`, ride)
	e.exec(`UPDATE bookings SET status = 'completed' WHERE id = $1`, b)
	e.want(e.do("POST", rp+"/location", dTok, pts(pt(18.70, 73.50, time.Now()))), 409, "tracking_off")
	e.want(e.do("POST", rp+"/heading", dTok, nil), 409, "invalid_state")
	e.want(e.do("GET", rp+"/live", pTok, nil), 200, "")
}

func TestRideLocationRateLimit(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user()
	ride := e.ride(driver, 10*time.Minute)
	e.want(e.do("POST", "/v1/rides/"+ride.String()+"/heading", dTok, nil), 200, "")
	for i := 0; i < 12; i++ {
		e.want(e.do("POST", "/v1/rides/"+ride.String()+"/location", dTok, pts(pt(18.53, 73.845, time.Now()))), 200, "")
	}
	r := e.do("POST", "/v1/rides/"+ride.String()+"/location", dTok, pts(pt(18.53, 73.845, time.Now())))
	e.want(r, 429, "rate_limited")
	if r.hdr.Get("Retry-After") == "" {
		t.Fatal("no Retry-After")
	}
}

func TestPurgeTrails(t *testing.T) {
	e := newEnv(t)
	driver, _ := e.user()
	pass, _ := e.user()
	old, recent, live := e.ride(driver, time.Hour), e.ride(driver, time.Hour), e.ride(driver, time.Hour)
	e.exec(`UPDATE rides SET status = 'completed', completed_at = now() - interval '25 hours' WHERE id = $1`, old)
	e.exec(`UPDATE rides SET status = 'cancelled', cancelled_at = now() - interval '2 hours' WHERE id = $1`, recent)
	for _, r := range []uuid.UUID{old, recent, live} {
		e.exec(`INSERT INTO ride_trail (ride_id, point, recorded_at) VALUES ($1, 'POINT(73.8 18.5)', now())`, r)
		e.exec(`INSERT INTO ride_live (ride_id, point, recorded_at) VALUES ($1, 'POINT(73.8 18.5)', now())`, r)
		b := e.booking(r, pass, "completed")
		e.exec(`INSERT INTO booking_live (booking_id, point, recorded_at) VALUES ($1, 'POINT(73.8 18.5)', now())`, b)
	}
	ctx := context.Background()
	if err := trip.StartPurge(ctx, trip.NewRepo(e.pool)); err != nil {
		t.Fatal(err)
	}
	if err := trip.StartPurge(ctx, trip.NewRepo(e.pool)); err != nil {
		t.Fatal(err)
	}
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = 'purge_trails' AND done_at IS NULL`); n != 1 {
		t.Fatalf("seeded purge jobs %d, want 1", n)
	}
	if ran, err := e.worker.RunOnce(ctx); err != nil || !ran {
		t.Fatalf("run purge: %v %v", ran, err)
	}
	if n := e.count(`SELECT count(*) FROM ride_trail WHERE ride_id = $1`, old); n != 0 {
		t.Fatal("old trail kept")
	}
	if n := e.count(`SELECT count(*) FROM ride_live WHERE ride_id = $1`, old); n != 0 {
		t.Fatal("old ride_live kept")
	}
	if n := e.count(`SELECT count(*) FROM booking_live l JOIN bookings b ON b.id = l.booking_id WHERE b.ride_id = $1`, old); n != 0 {
		t.Fatal("old booking_live kept")
	}
	if n := e.count(`SELECT count(*) FROM ride_trail WHERE ride_id IN ($1, $2)`, recent, live); n != 2 {
		t.Fatalf("recent/live trails %d, want 2", n)
	}
	if n := e.count(`SELECT count(*) FROM booking_live`); n != 2 {
		t.Fatalf("booking_live rows %d, want 2", n)
	}
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = 'purge_trails' AND done_at IS NULL AND run_at > now() + interval '50 minutes'`); n != 1 {
		t.Fatal("purge_trails did not reschedule itself in an hour")
	}
}
