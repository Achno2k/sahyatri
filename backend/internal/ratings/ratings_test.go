package ratings_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"sync"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/ratings"
)

type env struct {
	t      *testing.T
	pool   *pgxpool.Pool
	h      *chi.Mux
	tokens *authn.Tokens
	worker *jobs.Worker
	n      int
}

func newEnv(t *testing.T) *env {
	pool := testdb.New(t)
	tokens := authn.NewTokens("test-secret-test-secret-test-secret!")
	worker := jobs.NewWorker(pool, slog.New(slog.DiscardHandler))
	r := chi.NewRouter()
	r.Route("/v1", func(v1 chi.Router) {
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			ratings.Mount(authed, worker, ratings.NewService(ratings.NewRepo(pool)))
		})
	})
	return &env{t: t, pool: pool, h: r, tokens: tokens, worker: worker}
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(context.Background(), sql, args...); err != nil {
		e.t.Fatal(err)
	}
}

func (e *env) user() (uuid.UUID, string) {
	e.t.Helper()
	e.n++
	id := uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO users (id, name) VALUES ($1, $2)`, id, fmt.Sprint("U", e.n))
	tok, _, _ := e.tokens.Issue(id, uuid.Must(uuid.NewV7()))
	return id, tok
}

// booking makes a completed ride with one booking in status.
func (e *env) booking(driver, passenger uuid.UUID, status string) (rideID, bookingID uuid.UUID) {
	e.t.Helper()
	vid := uuid.Must(uuid.NewV7())
	rideID, bookingID = uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'M', 'S', 'W', 'MH12', 4)`, vid, driver)
	e.exec(`INSERT INTO rides (id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
		origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
		seats_total, seats_left, price_paise, fee_paise, booking_mode, status, completed_at)
		VALUES ($1, $2, $3, 'M','S','W','MH12','A', 'POINT(73 18)', 'B', 'POINT(72 19)', now() - interval '3 hours', 1000, 600, '', 4, 3, 100, 900, 'instant', 'completed', now() - interval '1 hour')`, rideID, driver, vid)
	e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
		VALUES ($1, $2, $3, 1, 100, 900, $4, now(), $5, 'h')`, bookingID, rideID, passenger, status, bookingID.String())
	return rideID, bookingID
}

type resp struct {
	code int
	body map[string]any
}

func (e *env) rate(token string, booking uuid.UUID, body any) resp {
	e.t.Helper()
	var buf bytes.Buffer
	_ = json.NewEncoder(&buf).Encode(body)
	req := httptest.NewRequest("POST", "/v1/bookings/"+booking.String()+"/rating", &buf)
	req.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, req)
	out := resp{code: w.Code}
	_ = json.Unmarshal(w.Body.Bytes(), &out.body)
	return out
}

func (e *env) want(r resp, code int, errCode string) {
	e.t.Helper()
	if r.code != code {
		e.t.Fatalf("status %d, want %d: %v", r.code, code, r.body)
	}
	if errCode != "" && r.body["error"].(map[string]any)["code"] != errCode {
		e.t.Fatalf("error %v, want %s", r.body, errCode)
	}
}

func (e *env) userRating(id uuid.UUID) (avg *float64, count int) {
	e.t.Helper()
	if err := e.pool.QueryRow(context.Background(), `SELECT rating_avg::float8, rating_count FROM users WHERE id = $1`, id).Scan(&avg, &count); err != nil {
		e.t.Fatal(err)
	}
	return avg, count
}

func TestBothRateReveals(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user()
	pass, pTok := e.user()
	_, oTok := e.user()
	_, b := e.booking(driver, pass, "completed")

	e.want(e.rate(pTok, b, map[string]any{"stars": 6}), 422, "validation_error")
	e.want(e.rate(oTok, b, map[string]any{"stars": 5}), 404, "not_found")
	e.want(e.rate(pTok, uuid.Must(uuid.NewV7()), map[string]any{"stars": 5}), 404, "not_found")

	r := e.rate(pTok, b, map[string]any{"stars": 4, "comment": "Smooth drive"})
	e.want(r, 201, "")
	if r.body["revealed"] != false || r.body["comment"] != "Smooth drive" {
		t.Fatalf("first rating %v", r.body)
	}
	if avg, n := e.userRating(driver); avg != nil || n != 0 {
		t.Fatalf("hidden rating counted: %v %d", avg, n)
	}
	e.want(e.rate(pTok, b, map[string]any{"stars": 5}), 409, "already_rated")

	r = e.rate(dTok, b, map[string]any{"stars": 5})
	e.want(r, 201, "")
	if r.body["revealed"] != true {
		t.Fatalf("second rating %v", r.body)
	}
	if avg, n := e.userRating(driver); avg == nil || *avg != 4 || n != 1 {
		t.Fatalf("driver rating %v %d", avg, n)
	}
	if avg, n := e.userRating(pass); avg == nil || *avg != 5 || n != 1 {
		t.Fatalf("passenger rating %v %d", avg, n)
	}

	// Average over several revealed ratings, rounded to one decimal.
	pass2, p2Tok := e.user()
	_, b2 := e.booking(driver, pass2, "completed")
	e.want(e.rate(p2Tok, b2, map[string]any{"stars": 5}), 201, "")
	e.want(e.rate(dTok, b2, map[string]any{"stars": 3}), 201, "")
	if avg, n := e.userRating(driver); *avg != 4.5 || n != 2 {
		t.Fatalf("driver avg %v count %d", *avg, n)
	}
}

func TestNotRateableAndRevealJob(t *testing.T) {
	e := newEnv(t)
	driver, _ := e.user()
	pass, pTok := e.user()
	_, confirmed := e.booking(driver, pass, "confirmed")
	e.want(e.rate(pTok, confirmed, map[string]any{"stars": 5}), 409, "not_rateable")

	ride, b := e.booking(driver, pass, "completed")
	e.want(e.rate(pTok, b, map[string]any{"stars": 2}), 201, "")

	// The job is scheduled for completed_at + 7 d; running it early only reschedules it.
	e.exec(`UPDATE jobs SET run_at = now() WHERE kind = 'reveal_ratings'`)
	if ran, err := e.worker.RunOnce(context.Background()); !ran || err != nil {
		t.Fatalf("ran=%v err=%v", ran, err)
	}
	if _, n := e.userRating(driver); n != 0 {
		t.Fatal("revealed before the window passed")
	}

	e.exec(`UPDATE rides SET completed_at = now() - interval '8 days' WHERE id = $1`, ride)
	e.want(e.rate(pTok, b, map[string]any{"stars": 2}), 409, "not_rateable")
	e.exec(`UPDATE jobs SET run_at = now() WHERE kind = 'reveal_ratings' AND done_at IS NULL`)
	if ran, err := e.worker.RunOnce(context.Background()); !ran || err != nil {
		t.Fatalf("ran=%v err=%v", ran, err)
	}
	if avg, n := e.userRating(driver); n != 1 || *avg != 2 {
		t.Fatalf("after reveal job: %v %d", avg, n)
	}
	// Running it again changes nothing.
	e.exec(`INSERT INTO jobs (id, kind, payload) VALUES (gen_random_uuid(), 'reveal_ratings', jsonb_build_object('booking_id', $1::text))`, b.String())
	if ran, err := e.worker.RunOnce(context.Background()); !ran || err != nil {
		t.Fatalf("ran=%v err=%v", ran, err)
	}
	if _, n := e.userRating(driver); n != 1 {
		t.Fatalf("second reveal changed count to %d", n)
	}
	var pending int
	_ = e.pool.QueryRow(context.Background(), `SELECT count(*) FROM jobs WHERE done_at IS NULL`).Scan(&pending)
	if pending != 0 {
		t.Fatalf("%d jobs left", pending)
	}
}

func TestConcurrentRevealsSharingDriver(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user()
	p1, t1 := e.user()
	p2, t2 := e.user()
	_, b1 := e.booking(driver, p1, "completed")
	_, b2 := e.booking(driver, p2, "completed")
	e.want(e.rate(dTok, b1, map[string]any{"stars": 5}), 201, "")
	e.want(e.rate(dTok, b2, map[string]any{"stars": 5}), 201, "")
	// Hold each insert's FK locks on the driver while the other reaches the reveal.
	e.exec(`CREATE FUNCTION slow_rating() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(0.3); RETURN NEW; END $$`)
	e.exec(`CREATE TRIGGER slow_rating AFTER INSERT ON ratings FOR EACH ROW EXECUTE FUNCTION slow_rating()`)
	codes := make(chan int, 2)
	var wg sync.WaitGroup
	for _, x := range []struct {
		tok string
		b   uuid.UUID
	}{{t1, b1}, {t2, b2}} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes <- e.rate(x.tok, x.b, map[string]any{"stars": 3}).code
		}()
	}
	wg.Wait()
	close(codes)
	for c := range codes {
		if c != 201 {
			t.Fatalf("concurrent second rating got %d", c)
		}
	}
	if avg, n := e.userRating(driver); n != 2 || *avg != 3 {
		t.Fatalf("driver rating %v count %d", avg, n)
	}
}
