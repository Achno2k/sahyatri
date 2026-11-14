package chat_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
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
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

type env struct {
	t      *testing.T
	pool   *pgxpool.Pool
	srv    *httptest.Server
	tokens *authn.Tokens
	worker *jobs.Worker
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
	r := chi.NewRouter()
	r.Route("/v1", func(v1 chi.Router) {
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			chat.Mount(v1, authed, chat.NewService(chat.NewRepo(pool), hub, photos), hub, tokens, users.OnboardedFunc(pool))
		})
	})
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return &env{t: t, pool: pool, srv: srv, tokens: tokens, worker: worker}
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(context.Background(), sql, args...); err != nil {
		e.t.Fatal(err)
	}
}

// user inserts a user (onboarded unless bare) and returns its ID and an access token.
func (e *env) user(onboarded bool) (uuid.UUID, string) {
	e.t.Helper()
	e.n++
	id := uuid.Must(uuid.NewV7())
	if onboarded {
		e.exec(`INSERT INTO users (id, phone, phone_verified_at, name, gender) VALUES ($1, $2, now(), $3, 'male')`, id, fmt.Sprintf("+9190000000%02d", e.n), fmt.Sprintf("U%d", e.n))
	} else {
		e.exec(`INSERT INTO users (id, name) VALUES ($1, '')`, id)
	}
	tok, _, err := e.tokens.Issue(id, uuid.Must(uuid.NewV7()))
	if err != nil {
		e.t.Fatal(err)
	}
	return id, tok
}

func (e *env) ride(driver uuid.UUID) uuid.UUID {
	e.t.Helper()
	vid, rid := uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'M', 'S', 'W', 'MH12', 4)`, vid, driver)
	e.exec(`INSERT INTO rides (id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
		origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
		seats_total, seats_left, price_paise, fee_paise, booking_mode)
		VALUES ($1, $2, $3, 'M','S','W','MH12','Pune', 'POINT(73.8 18.5)', 'Mumbai', 'POINT(72.8 19.0)', now() + interval '1 day', 150000, 10800, '', 4, 4, 50000, 1900, 'instant')`, rid, driver, vid)
	return rid
}

type resp struct {
	code int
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
	out := resp{code: res.StatusCode}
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

func items(r resp) []any { return r.body["items"].([]any) }

func TestChatFlow(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user(true)
	pass, pTok := e.user(true)
	_, oTok := e.user(true)
	_, newTok := e.user(false)
	rideID := e.ride(driver)
	openPath := "/v1/rides/" + rideID.String() + "/conversation"

	e.want(e.do("POST", openPath, newTok, nil), 403, "onboarding_required")
	e.want(e.do("POST", openPath, dTok, nil), 409, "own_ride")
	e.want(e.do("POST", "/v1/rides/"+uuid.NewString()+"/conversation", pTok, nil), 404, "not_found")
	c := e.do("POST", openPath, pTok, nil)
	e.want(c, 200, "")
	convID := c.body["id"].(string)
	if c.body["last_message"] != nil || c.body["last_seq"] != 0.0 || c.body["driver"].(map[string]any)["id"] != driver.String() ||
		c.body["ride"].(map[string]any)["origin_name"] != "Pune" {
		t.Fatalf("conversation %v", c.body)
	}
	if again := e.do("POST", openPath, pTok, nil); again.body["id"] != convID {
		t.Fatal("open twice made two conversations")
	}
	// The driver sees it only once it has a message.
	if n := len(items(e.do("GET", "/v1/conversations", dTok, nil))); n != 0 {
		t.Fatalf("driver sees %d empty conversations", n)
	}

	// Live socket for the driver.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	wsURL := "ws" + strings.TrimPrefix(e.srv.URL, "http") + "/v1/ws?access_token=" + dTok
	ws, _, err := websocket.Dial(ctx, wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.CloseNow()
	if _, res, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(e.srv.URL, "http")+"/v1/ws?access_token=bad", nil); err == nil || res.StatusCode != 401 {
		t.Fatalf("bad token socket: %v", err)
	}
	time.Sleep(50 * time.Millisecond) // let the server register the socket

	msgs := "/v1/conversations/" + convID + "/messages"
	e.want(e.do("POST", msgs, pTok, map[string]string{"client_msg_id": "c1", "body": strings.Repeat("x", 2001)}), 422, "validation_error")
	e.want(e.do("POST", msgs, oTok, map[string]string{"client_msg_id": "c1", "body": "hi"}), 404, "not_found")
	m := e.do("POST", msgs, pTok, map[string]string{"client_msg_id": "c1", "body": "Hi, is the seat free?"})
	e.want(m, 201, "")
	if m.body["seq"] != 1.0 || m.body["sender_id"] != pass.String() {
		t.Fatalf("message %v", m.body)
	}
	_, data, err := ws.Read(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var f struct {
		Type    string         `json:"type"`
		Message map[string]any `json:"message"`
	}
	if err := json.Unmarshal(data, &f); err != nil || f.Type != "message" || f.Message["id"] != m.body["id"] {
		t.Fatalf("frame %s (%v)", data, err)
	}
	// Repeat client_msg_id returns the stored message.
	rep := e.do("POST", msgs, pTok, map[string]string{"client_msg_id": "c1", "body": "different"})
	e.want(rep, 200, "")
	if rep.body["id"] != m.body["id"] {
		t.Fatal("repeat stored a new message")
	}
	e.want(e.do("POST", msgs, dTok, map[string]string{"client_msg_id": "c1", "body": "Yes!"}), 201, "")

	l := e.do("GET", msgs+"?after_seq=1", pTok, nil)
	e.want(l, 200, "")
	if got := items(l); len(got) != 1 || got[0].(map[string]any)["seq"] != 2.0 {
		t.Fatalf("after_seq=1: %v", l.body)
	}
	e.want(e.do("GET", msgs, oTok, nil), 404, "not_found")
	e.want(e.do("GET", msgs+"?after_seq=-1", pTok, nil), 422, "validation_error")

	cl := e.do("GET", "/v1/conversations", dTok, nil)
	e.want(cl, 200, "")
	if got := items(cl); len(got) != 1 || got[0].(map[string]any)["last_message"].(map[string]any)["body"] != "Yes!" {
		t.Fatalf("driver conversations %v", cl.body)
	}
	var pushes int
	_ = e.pool.QueryRow(context.Background(), `SELECT count(*) FROM jobs WHERE kind = 'send_push'`).Scan(&pushes)
	if pushes != 2 {
		t.Fatalf("send_push jobs %d, want 2", pushes)
	}
	for range 2 {
		if ran, err := e.worker.RunOnce(context.Background()); !ran || err != nil {
			t.Fatalf("worker ran=%v err=%v", ran, err)
		}
	}
	var failed int
	_ = e.pool.QueryRow(context.Background(), `SELECT count(*) FROM jobs WHERE done_at IS NULL`).Scan(&failed)
	if failed != 0 {
		t.Fatalf("%d push jobs not done", failed)
	}
}

func TestChatLimits(t *testing.T) {
	e := newEnv(t)
	driver, _ := e.user(true)
	_, pTok := e.user(true)
	var conv string
	for i := range 11 {
		r := e.do("POST", "/v1/rides/"+e.ride(driver).String()+"/conversation", pTok, nil)
		if i == 10 {
			e.want(r, 429, "rate_limited")
			break
		}
		e.want(r, 200, "")
		conv = r.body["id"].(string)
	}
	for i := range 21 {
		r := e.do("POST", "/v1/conversations/"+conv+"/messages", pTok, map[string]string{"client_msg_id": fmt.Sprint(i), "body": "x"})
		if i == 20 {
			e.want(r, 429, "rate_limited")
			break
		}
		e.want(r, 201, "")
	}
}

func TestMessageLimitAcrossConversations(t *testing.T) {
	e := newEnv(t)
	driver, _ := e.user(true)
	pass, pTok := e.user(true)
	var convs []string
	for range 2 {
		r := e.do("POST", "/v1/rides/"+e.ride(driver).String()+"/conversation", pTok, nil)
		e.want(r, 200, "")
		convs = append(convs, r.body["id"].(string))
	}
	for i := range 19 {
		e.want(e.do("POST", "/v1/conversations/"+convs[0]+"/messages", pTok, map[string]string{"client_msg_id": fmt.Sprint(i), "body": "x"}), 201, "")
	}
	// Slow inserts so both sends would read 19 before either commits without the sender lock.
	e.exec(`CREATE FUNCTION slow_msg() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(0.3); RETURN NEW; END $$`)
	e.exec(`CREATE TRIGGER slow_msg BEFORE INSERT ON messages FOR EACH ROW EXECUTE FUNCTION slow_msg()`)
	codes := make(chan int, 2)
	var wg sync.WaitGroup
	for _, c := range convs {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes <- e.do("POST", "/v1/conversations/"+c+"/messages", pTok, map[string]string{"client_msg_id": "concurrent", "body": "x"}).code
		}()
	}
	wg.Wait()
	close(codes)
	var got []int
	for c := range codes {
		got = append(got, c)
	}
	var n int
	_ = e.pool.QueryRow(context.Background(), `SELECT count(*) FROM messages WHERE sender_id = $1`, pass).Scan(&n)
	if n != 20 || !slices.Contains(got, 201) || !slices.Contains(got, 429) {
		t.Fatalf("stored %d messages, statuses %v; want 20 and one 201 + one 429", n, got)
	}
}

func TestOpenForBooking(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user(true)
	pass, pTok := e.user(true)
	_, oTok := e.user(true)
	ride := e.ride(driver)
	booking := func(status string) string {
		id := uuid.Must(uuid.NewV7())
		e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
			VALUES ($1, $2, $3, 1, 0, 0, $4, now(), $5, 'h')`, id, ride, pass, status, id.String())
		return id.String()
	}
	var b string
	for _, st := range []string{"declined", "cancelled", "expired", "awaiting_payment"} {
		b = booking(st)
		e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", dTok, nil), 409, "invalid_state")
	}
	e.exec(`UPDATE bookings SET status = 'confirmed' WHERE id = $1`, b) // the live awaiting_payment one
	e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", oTok, nil), 404, "not_found")
	e.want(e.do("POST", "/v1/bookings/"+uuid.NewString()+"/conversation", dTok, nil), 404, "not_found")

	// Driver first, concurrently: one conversation for (ride, passenger).
	ids := make([]string, 8)
	var wg sync.WaitGroup
	for i := range ids {
		wg.Go(func() {
			r := e.do("POST", "/v1/bookings/"+b+"/conversation", dTok, nil)
			if r.code == 200 {
				ids[i] = r.body["id"].(string)
			}
		})
	}
	wg.Wait()
	for _, id := range ids {
		if id == "" || id != ids[0] {
			t.Fatalf("concurrent opens: %v", ids)
		}
	}
	r := e.do("POST", "/v1/bookings/"+b+"/conversation", pTok, nil)
	e.want(r, 200, "")
	if r.body["id"] != ids[0] || r.body["passenger"].(map[string]any)["id"] != pass.String() || r.body["driver"].(map[string]any)["id"] != driver.String() {
		t.Fatalf("passenger open: %v", r.body)
	}
	if r := e.do("POST", "/v1/rides/"+ride.String()+"/conversation", pTok, nil); r.body["id"] != ids[0] {
		t.Fatalf("ride open differs: %v", r.body)
	}
	var n int
	if err := e.pool.QueryRow(context.Background(), `SELECT count(*) FROM conversations`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("conversations %d %v", n, err)
	}
	// The driver can now message first.
	e.want(e.do("POST", "/v1/conversations/"+ids[0]+"/messages", dTok, map[string]string{"client_msg_id": "1", "body": "Hi, I'm at the gate"}), 201, "")

	e.exec(`UPDATE bookings SET status = 'completed' WHERE id = $1`, b)
	e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", dTok, nil), 200, "")
	e.exec(`UPDATE bookings SET status = 'pending_approval' WHERE id = $1`, b)
	e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", pTok, nil), 200, "")

	_, bareTok := e.user(false)
	e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", bareTok, nil), 403, "")
}

func (e *env) paidBooking(ride, passenger uuid.UUID) string {
	e.t.Helper()
	id := uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
		VALUES ($1, $2, $3, 1, 0, 0, 'confirmed', now(), $4, 'h')`, id, ride, passenger, id.String())
	return id.String()
}

// Passenger opens by ride while the driver opens by booking: same conversation, no 500.
func TestOpenBothRoutesRace(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user(true)
	pass, pTok := e.user(true)
	ride := e.ride(driver)
	b := e.paidBooking(ride, pass)
	// Hold only the ride route's plain insert open, so an unserialized booking route (ON CONFLICT insert) would win
	// and the ride route would then hit the unique constraint.
	e.exec(`CREATE FUNCTION pause_insert() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
		IF position('ON CONFLICT' IN current_query()) = 0 THEN PERFORM pg_sleep(1); END IF; RETURN NEW; END $$`)
	e.exec(`CREATE TRIGGER pause_insert BEFORE INSERT ON conversations FOR EACH ROW EXECUTE FUNCTION pause_insert()`)
	legacy := make(chan resp, 1)
	go func() { legacy <- e.do("POST", "/v1/rides/"+ride.String()+"/conversation", pTok, nil) }()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		var sleeping bool
		if err := e.pool.QueryRow(context.Background(), `SELECT EXISTS (SELECT 1 FROM pg_stat_activity
			WHERE datname = current_database() AND wait_event = 'PgSleep')`).Scan(&sleeping); err != nil {
			t.Fatal(err)
		}
		if sleeping {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("insert did not pause")
		}
	}
	byBooking := e.do("POST", "/v1/bookings/"+b+"/conversation", dTok, nil)
	byRide := <-legacy
	e.want(byBooking, 200, "")
	e.want(byRide, 200, "")
	if byBooking.body["id"] != byRide.body["id"] {
		t.Fatalf("two conversations: %v %v", byBooking.body["id"], byRide.body["id"])
	}
}

// Both routes share the passenger's 10 new conversations per day; existing ones still open at the limit.
func TestOpenForBookingDailyLimit(t *testing.T) {
	e := newEnv(t)
	driver, dTok := e.user(true)
	pass, pTok := e.user(true)
	var first string
	for i := range 10 {
		ride := e.ride(driver)
		b := e.paidBooking(ride, pass)
		if i%2 == 0 {
			e.want(e.do("POST", "/v1/rides/"+ride.String()+"/conversation", pTok, nil), 200, "")
		} else {
			e.want(e.do("POST", "/v1/bookings/"+b+"/conversation", dTok, nil), 200, "")
		}
		if i == 0 {
			first = b
		}
	}
	e.want(e.do("POST", "/v1/bookings/"+e.paidBooking(e.ride(driver), pass)+"/conversation", dTok, nil), 429, "rate_limited")
	e.want(e.do("POST", "/v1/bookings/"+first+"/conversation", dTok, nil), 200, "")
}
