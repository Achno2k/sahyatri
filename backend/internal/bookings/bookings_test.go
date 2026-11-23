package bookings_test

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/bookings"
	"github.com/Achno2k/sahyatri/backend/internal/payments"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

type env struct {
	t     *testing.T
	ctx   context.Context
	pool  *pgxpool.Pool
	svc   *bookings.Svc
	pay   *payments.Svc
	clock time.Time
	hub   *fakeHub
}

type fakeRides struct{}

func (fakeRides) Get(_ context.Context, _, rideID uuid.UUID) (rides.Ride, error) {
	return rides.Ride{Summary: rides.Summary{ID: rideID}}, nil
}

type sent struct {
	ev    bookings.RideTripEvent
	users []uuid.UUID
}

type fakeHub struct {
	mu   sync.Mutex
	sent []sent
}

func (h *fakeHub) Publish(v any, userIDs ...uuid.UUID) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sent = append(h.sent, sent{v.(bookings.RideTripEvent), userIDs})
}

// take returns the ride_trip events sent so far and clears the list.
func (h *fakeHub) take() []sent {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := h.sent
	h.sent = nil
	return out
}

// newEnv runs with the booking fee on (phase 1 behaviour); newEnvFee picks the switch.
func newEnv(t *testing.T) *env { return newEnvFee(t, true) }

func newEnvFee(t *testing.T, fee bool) *env {
	pool := testdb.New(t)
	gw := payments.Dev{OrderAmount: payments.DevOrderAmount(pool)}
	e := &env{t: t, ctx: context.Background(), pool: pool, clock: time.Now().UTC(), hub: &fakeHub{}}
	e.svc = bookings.NewService(bookings.NewRepo(pool), gw, "https://cdn.test", fee, fakeRides{}, e.hub)
	e.svc.Now = func() time.Time { return e.clock }
	e.pay = payments.NewService(payments.NewRepo(pool), gw, e.svc, "whsec", slog.New(slog.NewTextHandler(io.Discard, nil)))
	e.pay.Now = func() time.Time { return e.clock }
	return e
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(e.ctx, sql, args...); err != nil {
		e.t.Fatalf("exec %q: %v", sql, err)
	}
}

func (e *env) user(name string) uuid.UUID {
	id := uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO users (id, phone, phone_verified_at, name, gender) VALUES ($1, $2, now(), $3, 'female')`,
		id, fmt.Sprintf("+9198%08d", time.Now().UnixNano()%1e8), name)
	return id
}

// ride publishes a scheduled ride departing in `in`, fee 900 paise per seat.
func (e *env) ride(driver uuid.UUID, mode string, seats int, in time.Duration) uuid.UUID {
	vid, rid := uuid.Must(uuid.NewV7()), uuid.Must(uuid.NewV7())
	e.exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats) VALUES ($1, $2, 'Maruti', 'Swift', 'White', 'MH12AB1234', 4)`, vid, driver)
	e.exec(`INSERT INTO rides (id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
		origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
		seats_total, seats_left, price_paise, fee_paise, booking_mode)
		VALUES ($1, $2, $3, 'Maruti', 'Swift', 'White', 'MH12AB1234',
		'Pune', ST_GeogFromText('POINT(73.85 18.52)'), 'Mumbai', ST_GeogFromText('POINT(72.87 19.07)'), $4, 150000, 3600, 'abc',
		$5, $5, 25000, 900, $6)`, rid, driver, vid, e.clock.Add(in), seats, mode)
	return rid
}

func (e *env) request(passenger, rideID uuid.UUID, seats int) (bookings.Booking, error) {
	b, _, err := e.svc.Request(e.ctx, passenger, rideID, uuid.NewString(), seats)
	return b, err
}

func (e *env) mustRequest(passenger, rideID uuid.UUID, seats int) bookings.Booking {
	e.t.Helper()
	b, err := e.request(passenger, rideID, seats)
	if err != nil {
		e.t.Fatalf("request: %v", err)
	}
	return b
}

func (e *env) pay1(passenger uuid.UUID, b bookings.Booking) bookings.Booking {
	e.t.Helper()
	out, err := e.svc.VerifyPayment(e.ctx, passenger, b.ID, bookings.VerifyBody{OrderID: *b.Payment.GatewayOrderID, PaymentID: "dev_pay_x", Signature: "dev"})
	if err != nil {
		e.t.Fatalf("verify: %v", err)
	}
	return out
}

func (e *env) get(caller, id uuid.UUID) bookings.Booking {
	e.t.Helper()
	b, err := e.svc.Get(e.ctx, caller, id)
	if err != nil {
		e.t.Fatalf("get: %v", err)
	}
	return b
}

// invariant: held + confirmed + seats_left = seats_total.
func (e *env) invariant(rideID uuid.UUID) {
	e.t.Helper()
	var total, left, live int
	err := e.pool.QueryRow(e.ctx, `SELECT r.seats_total, r.seats_left, coalesce((SELECT sum(seats) FROM bookings
		WHERE ride_id = r.id AND status IN ('awaiting_payment','pending_approval','confirmed')), 0) FROM rides r WHERE r.id = $1`, rideID).Scan(&total, &left, &live)
	if err != nil {
		e.t.Fatal(err)
	}
	if live+left != total {
		e.t.Fatalf("seat invariant broken: live %d + left %d != total %d", live, left, total)
	}
}

func (e *env) seatsLeft(rideID uuid.UUID) int {
	var n int
	if err := e.pool.QueryRow(e.ctx, `SELECT seats_left FROM rides WHERE id = $1`, rideID).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

func (e *env) jobs(kind string) int {
	var n int
	if err := e.pool.QueryRow(e.ctx, `SELECT count(*) FROM jobs WHERE kind = $1 AND done_at IS NULL`, kind).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

type refundRow struct {
	amount         int
	reason, status string
}

func (e *env) refunds(bookingID uuid.UUID) []refundRow {
	rows, err := e.pool.Query(e.ctx, `SELECT amount_paise, reason, status FROM refunds WHERE booking_id = $1 ORDER BY created_at`, bookingID)
	if err != nil {
		e.t.Fatal(err)
	}
	defer rows.Close()
	var out []refundRow
	for rows.Next() {
		var r refundRow
		if err := rows.Scan(&r.amount, &r.reason, &r.status); err != nil {
			e.t.Fatal(err)
		}
		out = append(out, r)
	}
	return out
}

func wantCode(t *testing.T, err error, code string) {
	t.Helper()
	var apiErr *httpx.Error
	if !errors.As(err, &apiErr) || apiErr.Code != code {
		t.Fatalf("want %s, got %v", code, err)
	}
}

func bookingJob(id uuid.UUID) json.RawMessage {
	b, _ := json.Marshal(map[string]uuid.UUID{"booking_id": id})
	return b
}

func TestRequestAndPayInstant(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)

	b := e.mustRequest(p, r, 2)
	if b.Status != "awaiting_payment" || b.FeeTotalPaise != 1800 || b.SeatPricePaise != 25000 {
		t.Fatalf("booking %+v", b)
	}
	if !b.HoldExpiresAt.Equal(e.clock.Add(10 * time.Minute)) {
		t.Fatalf("hold %v", b.HoldExpiresAt)
	}
	if b.Payment == nil || b.Payment.Status != "created" || b.Payment.AmountPaise != 1800 || !b.Payment.DevMode || b.Payment.GatewayOrderID == nil {
		t.Fatalf("payment %+v", b.Payment)
	}
	if b.Ride.Vehicle.Plate != nil {
		t.Fatal("plate shown before confirmation")
	}
	if e.seatsLeft(r) != 1 || e.jobs(bookings.JobExpireCheckout) != 1 {
		t.Fatal("seats not held or no expire job")
	}
	e.invariant(r)

	b = e.pay1(p, b)
	if b.Status != "confirmed" || b.PaidAt == nil || b.ConfirmedAt == nil || b.Payment.Status != "paid" || b.Ride.Vehicle.Plate == nil {
		t.Fatalf("after pay %+v", b)
	}
	e.invariant(r)

	// Verify again: idempotent, no duplicate refund.
	b = e.pay1(p, b)
	if b.Status != "confirmed" || len(e.refunds(b.ID)) != 0 {
		t.Fatal("repeat verify changed state")
	}
	// Driver sees it without payment details; strangers get 404.
	if db := e.get(d, b.ID); db.Payment != nil || db.Refund != nil {
		t.Fatal("driver sees payment")
	}
	_, err := e.svc.Get(e.ctx, e.user("Stranger"), b.ID)
	wantCode(t, err, "not_found")
	// Expire job after a confirmed payment does nothing.
	e.clock = e.clock.Add(time.Hour)
	if err := e.svc.ExpireCheckout(e.ctx, bookingJob(b.ID)); err != nil {
		t.Fatal(err)
	}
	if e.get(p, b.ID).Status != "confirmed" {
		t.Fatal("expire touched confirmed booking")
	}
}

func TestVerifyRejects(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	b := e.mustRequest(p, e.ride(d, "instant", 3, 24*time.Hour), 1)
	_, err := e.svc.VerifyPayment(e.ctx, p, b.ID, bookings.VerifyBody{OrderID: "dev_order_other", PaymentID: "x", Signature: "dev"})
	wantCode(t, err, "payment_invalid")
	_, err = e.svc.VerifyPayment(e.ctx, p, b.ID, bookings.VerifyBody{OrderID: *b.Payment.GatewayOrderID, PaymentID: "x", Signature: "bad"})
	wantCode(t, err, "payment_invalid")
	_, err = e.svc.VerifyPayment(e.ctx, d, b.ID, bookings.VerifyBody{OrderID: *b.Payment.GatewayOrderID, PaymentID: "x", Signature: "dev"})
	wantCode(t, err, "not_found")
}

func TestRequestRules(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 2, 24*time.Hour)

	_, err := e.request(d, r, 1)
	wantCode(t, err, "own_ride")
	_, err = e.request(p, r, 3)
	wantCode(t, err, "seats_unavailable")
	_, err = e.request(p, uuid.New(), 1)
	wantCode(t, err, "not_found")

	// Idempotency: same key + body returns the same booking; different body is a conflict.
	b1, created, err := e.svc.Request(e.ctx, p, r, "key-12345", 1)
	if err != nil || !created {
		t.Fatal(err)
	}
	b2, created, err := e.svc.Request(e.ctx, p, r, "key-12345", 1)
	if err != nil || created || b2.ID != b1.ID {
		t.Fatalf("repeat: %v %v", err, created)
	}
	_, _, err = e.svc.Request(e.ctx, p, r, "key-12345", 2)
	wantCode(t, err, "idempotency_conflict")
	e.invariant(r)

	_, err = e.request(p, r, 1)
	wantCode(t, err, "already_booked")

	// Max 2 unpaid holds.
	e.mustRequest(p, e.ride(d, "instant", 2, 24*time.Hour), 1)
	_, err = e.request(p, e.ride(d, "instant", 2, 24*time.Hour), 1)
	wantCode(t, err, "too_many_holds")

	// Approval rides close 5 h before departure; instant ones at departure, hold cut there.
	q := e.user("Q")
	_, err = e.request(q, e.ride(d, "approval", 2, 4*time.Hour), 1)
	wantCode(t, err, "booking_closed")
	_, err = e.request(q, e.ride(d, "instant", 2, -time.Minute), 1)
	wantCode(t, err, "booking_closed")
	bi := e.mustRequest(q, e.ride(d, "instant", 2, 5*time.Minute), 1)
	if !bi.HoldExpiresAt.Equal(e.clock.Add(5 * time.Minute)) {
		t.Fatalf("instant hold not cut at departure: %v", bi.HoldExpiresAt)
	}
	ba := e.mustRequest(q, e.ride(d, "approval", 2, 5*time.Hour+3*time.Minute), 1)
	if !ba.HoldExpiresAt.Equal(e.clock.Add(3 * time.Minute)) {
		t.Fatalf("approval hold not cut at depart-5h: %v", ba.HoldExpiresAt)
	}
}

func TestConcurrentLastSeat(t *testing.T) {
	e := newEnv(t)
	d := e.user("Driver")
	r := e.ride(d, "instant", 1, 24*time.Hour)
	ps := []uuid.UUID{e.user("A"), e.user("B")}
	errs := make([]error, 2)
	var wg sync.WaitGroup
	for i := range ps {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			_, errs[i] = e.request(ps[i], r, 1)
		}(i)
	}
	wg.Wait()
	wins := 0
	for _, err := range errs {
		if err == nil {
			wins++
		} else {
			wantCode(t, err, "seats_unavailable")
		}
	}
	if wins != 1 || e.seatsLeft(r) != 0 {
		t.Fatalf("wins %d, seats_left %d", wins, e.seatsLeft(r))
	}
	e.invariant(r)
}

func TestExpireCheckoutAndLateCapture(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	b := e.mustRequest(p, r, 2)

	if err := e.svc.ExpireCheckout(e.ctx, bookingJob(b.ID)); err == nil {
		t.Fatal("expire before hold should report not due")
	}
	e.clock = e.clock.Add(11 * time.Minute)
	if err := e.svc.ExpireCheckout(e.ctx, bookingJob(b.ID)); err != nil {
		t.Fatal(err)
	}
	if got := e.get(p, b.ID); got.Status != "expired" || got.ClosedAt == nil || e.seatsLeft(r) != 3 {
		t.Fatalf("not expired: %s", got.Status)
	}
	e.invariant(r)

	// Capture after expiry: stays expired, full late_capture refund.
	got := e.pay1(p, b)
	if got.Status != "expired" || got.Refund == nil || got.Refund.Reason != "late_capture" || got.Refund.AmountPaise != 1800 {
		t.Fatalf("late capture: %+v %+v", got.Status, got.Refund)
	}
	if e.jobs(payments.JobSubmitRefund) != 1 {
		t.Fatal("no submit_refund job")
	}
	e.invariant(r)
}

func TestCaptureAfterHoldBeforeJob(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	b := e.mustRequest(p, r, 1)
	e.clock = e.clock.Add(11 * time.Minute) // hold passed, expire job not run yet
	got := e.pay1(p, b)
	if got.Status != "expired" || got.Refund == nil || got.Refund.Reason != "late_capture" || e.seatsLeft(r) != 3 {
		t.Fatalf("capture after hold: %s %+v", got.Status, got.Refund)
	}
	e.invariant(r)
}

func TestApprovalFlow(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "approval", 3, 48*time.Hour)
	b := e.pay1(p, e.mustRequest(p, r, 1))
	if b.Status != "pending_approval" || b.ApprovalExpiresAt == nil || !b.ApprovalExpiresAt.Equal(e.clock.Add(12*time.Hour)) {
		t.Fatalf("pending: %s %v", b.Status, b.ApprovalExpiresAt)
	}
	if e.jobs(bookings.JobExpireApproval) != 1 {
		t.Fatal("no expire_approval job")
	}
	_, err := e.svc.Accept(e.ctx, p, b.ID)
	wantCode(t, err, "not_found")
	got, err := e.svc.Accept(e.ctx, d, b.ID)
	if err != nil || got.Status != "confirmed" || got.ConfirmedAt == nil {
		t.Fatalf("accept: %v", err)
	}
	_, err = e.svc.Accept(e.ctx, d, b.ID)
	wantCode(t, err, "invalid_state")
	e.invariant(r)

	// Approval deadline capped at depart-5h.
	r2 := e.ride(d, "approval", 3, 10*time.Hour)
	b2 := e.pay1(p, e.mustRequest(p, r2, 1))
	if !b2.ApprovalExpiresAt.Equal(e.clock.Add(5 * time.Hour)) {
		t.Fatalf("approval deadline %v", b2.ApprovalExpiresAt)
	}
}

func TestDeclineAndExpireApproval(t *testing.T) {
	e := newEnv(t)
	d, p, q := e.user("Driver"), e.user("P"), e.user("Q")
	r := e.ride(d, "approval", 3, 48*time.Hour)
	b1 := e.pay1(p, e.mustRequest(p, r, 1))
	b2 := e.pay1(q, e.mustRequest(q, r, 2))

	got, err := e.svc.Decline(e.ctx, d, b1.ID)
	if err != nil || got.Status != "declined" {
		t.Fatalf("decline: %v", err)
	}
	if rf := e.refunds(b1.ID); len(rf) != 1 || rf[0].reason != "declined" || rf[0].amount != 900 {
		t.Fatalf("decline refund %+v", rf)
	}
	e.invariant(r)

	if err := e.svc.ExpireApproval(e.ctx, bookingJob(b2.ID)); err == nil {
		t.Fatal("expire_approval before deadline should report not due")
	}
	e.clock = e.clock.Add(13 * time.Hour)
	_, err = e.svc.Accept(e.ctx, d, b2.ID)
	wantCode(t, err, "deadline_passed")
	if err := e.svc.ExpireApproval(e.ctx, bookingJob(b2.ID)); err != nil {
		t.Fatal(err)
	}
	if got := e.get(q, b2.ID); got.Status != "expired" || got.Refund == nil || got.Refund.Reason != "expired" || got.Refund.AmountPaise != 1800 {
		t.Fatalf("expire approval: %s %+v", got.Status, got.Refund)
	}
	if e.seatsLeft(r) != 3 {
		t.Fatal("seats not released")
	}
	e.invariant(r)
}

func TestPassengerCancel(t *testing.T) {
	e := newEnv(t)
	d := e.user("Driver")
	reason := "plans changed"

	// awaiting_payment: release, no refund; a later capture is refunded as late_capture.
	p := e.user("P1")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	b := e.mustRequest(p, r, 2)
	got, err := e.svc.Cancel(e.ctx, p, b.ID, &reason)
	if err != nil || got.Status != "cancelled" || *got.CancelledBy != "passenger" || *got.CancelReason != reason || got.Refund != nil {
		t.Fatalf("cancel awaiting: %v %+v", err, got)
	}
	e.invariant(r)
	if got = e.pay1(p, b); got.Status != "cancelled" || got.Refund == nil || got.Refund.Reason != "late_capture" {
		t.Fatalf("late capture on cancelled: %s %+v", got.Status, got.Refund)
	}
	_, err = e.svc.Cancel(e.ctx, p, b.ID, nil)
	wantCode(t, err, "invalid_state")
	_, err = e.svc.Cancel(e.ctx, d, b.ID, nil)
	wantCode(t, err, "not_found")

	// confirmed, 5 h or more before departure: full refund.
	p2 := e.user("P2")
	r2 := e.ride(d, "instant", 3, 5*time.Hour)
	b2 := e.pay1(p2, e.mustRequest(p2, r2, 2))
	got, _ = e.svc.Cancel(e.ctx, p2, b2.ID, nil)
	if got.Refund == nil || got.Refund.AmountPaise != 1800 || got.Refund.Reason != "passenger_cancelled" {
		t.Fatalf("full refund: %+v", got.Refund)
	}
	e.invariant(r2)

	// confirmed, under 5 h: 50%.
	p3 := e.user("P3")
	r3 := e.ride(d, "instant", 3, 4*time.Hour)
	b3 := e.pay1(p3, e.mustRequest(p3, r3, 1))
	got, _ = e.svc.Cancel(e.ctx, p3, b3.ID, nil)
	if got.Refund == nil || got.Refund.AmountPaise != 450 {
		t.Fatalf("half refund: %+v", got.Refund)
	}
	if e.seatsLeft(r3) != 3 {
		t.Fatal("seats not released")
	}
	e.invariant(r3)

	// pending_approval: full refund.
	p4 := e.user("P4")
	r4 := e.ride(d, "approval", 3, 48*time.Hour)
	b4 := e.pay1(p4, e.mustRequest(p4, r4, 1))
	got, _ = e.svc.Cancel(e.ctx, p4, b4.ID, nil)
	if got.Refund == nil || got.Refund.AmountPaise != 900 {
		t.Fatalf("pending refund: %+v", got.Refund)
	}
	e.invariant(r4)
}

func TestDriverCancelRide(t *testing.T) {
	e := newEnv(t)
	d := e.user("Driver")
	r := e.ride(d, "approval", 4, 48*time.Hour)
	pa, pb, pc := e.user("A"), e.user("B"), e.user("C")
	awaiting := e.mustRequest(pa, r, 1)
	pending := e.pay1(pb, e.mustRequest(pb, r, 1))
	confirmed := e.pay1(pc, e.mustRequest(pc, r, 2))
	if _, err := e.svc.Accept(e.ctx, d, confirmed.ID); err != nil {
		t.Fatal(err)
	}

	wantCode(t, e.svc.CancelRide(e.ctx, pa, r, nil), "not_found")
	reason := "car broke"
	if err := e.svc.CancelRide(e.ctx, d, r, &reason); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		id     uuid.UUID
		p      uuid.UUID
		refund int
	}{{awaiting.ID, pa, 0}, {pending.ID, pb, 900}, {confirmed.ID, pc, 1800}} {
		got := e.get(c.p, c.id)
		if got.Status != "cancelled" || *got.CancelledBy != "driver" {
			t.Fatalf("booking %s: %s", c.id, got.Status)
		}
		if (c.refund == 0) != (got.Refund == nil) || (got.Refund != nil && (got.Refund.AmountPaise != int32(c.refund) || got.Refund.Reason != "driver_cancelled")) {
			t.Fatalf("refund %+v want %d", got.Refund, c.refund)
		}
	}
	if e.seatsLeft(r) != 4 || e.get(pb, pending.ID).Ride.Status != "cancelled" {
		t.Fatal("ride not cancelled or seats not restored")
	}
	wantCode(t, e.svc.CancelRide(e.ctx, d, r, nil), "invalid_state")
	_, err := e.request(e.user("D"), r, 1)
	wantCode(t, err, "booking_closed")
}

func TestCompleteRideAndRate(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 2*time.Hour)
	b := e.pay1(p, e.mustRequest(p, r, 1))
	payload, _ := json.Marshal(map[string]uuid.UUID{"ride_id": r})

	// Not due: reschedules itself at the due time.
	if err := e.svc.CompleteRideJob(e.ctx, payload); err != nil {
		t.Fatal(err)
	}
	var runAt time.Time
	if err := e.pool.QueryRow(e.ctx, `SELECT run_at FROM jobs WHERE kind = 'complete_ride'`).Scan(&runAt); err != nil {
		t.Fatal(err)
	}
	if !runAt.Equal(e.clock.Add(4 * time.Hour)) { // depart 2 h + duration 1 h + 1 h
		t.Fatalf("rescheduled at %v", runAt)
	}
	if e.get(p, b.ID).Status != "confirmed" {
		t.Fatal("completed early")
	}

	e.clock = e.clock.Add(4 * time.Hour)
	for range 2 { // idempotent
		if err := e.svc.CompleteRideJob(e.ctx, payload); err != nil {
			t.Fatal(err)
		}
	}
	got := e.get(p, b.ID)
	if got.Status != "completed" || got.Ride.Status != "completed" || !got.CanRate || !e.get(d, b.ID).CanRate {
		t.Fatalf("complete: %s ride %s can_rate %v", got.Status, got.Ride.Status, got.CanRate)
	}
	if got.MyRating != nil {
		t.Fatal("my_rating before rating")
	}
	e.exec(`INSERT INTO ratings (id, booking_id, rater_id, ratee_id, stars, comment) VALUES ($1, $2, $3, $4, 5, 'Smooth')`, uuid.Must(uuid.NewV7()), b.ID, p, d)
	if e.get(p, b.ID).CanRate || !e.get(d, b.ID).CanRate {
		t.Fatal("can_rate must follow the caller's own rating")
	}
	// Unrevealed: the rater sees their own rating, the ratee sees nothing.
	if mr := e.get(p, b.ID).MyRating; mr == nil || mr.Stars != 5 || mr.Comment == nil || *mr.Comment != "Smooth" {
		t.Fatalf("passenger my_rating %+v", mr)
	}
	if mr := e.get(d, b.ID).MyRating; mr != nil {
		t.Fatalf("driver sees the passenger's unrevealed rating: %+v", mr)
	}
	e.exec(`INSERT INTO ratings (id, booking_id, rater_id, ratee_id, stars) VALUES ($1, $2, $3, $4, 3)`, uuid.Must(uuid.NewV7()), b.ID, d, p)
	if dm, pm := e.get(d, b.ID).MyRating, e.get(p, b.ID).MyRating; dm == nil || dm.Stars != 3 || dm.Comment != nil || pm.Stars != 5 {
		t.Fatalf("my_rating per side: driver %+v passenger %+v", dm, pm)
	}
	e.clock = e.clock.Add(8 * 24 * time.Hour)
	if e.get(d, b.ID).CanRate {
		t.Fatal("can_rate after 7 days")
	}

	// Cancelled ride: job does nothing.
	r2 := e.ride(d, "instant", 3, time.Hour)
	if err := e.svc.CancelRide(e.ctx, d, r2, nil); err != nil {
		t.Fatal(err)
	}
	p2, _ := json.Marshal(map[string]uuid.UUID{"ride_id": r2})
	if err := e.svc.CompleteRideJob(e.ctx, p2); err != nil {
		t.Fatal(err)
	}
	var status string
	if err := e.pool.QueryRow(e.ctx, `SELECT status FROM rides WHERE id = $1`, r2).Scan(&status); err != nil || status != "cancelled" {
		t.Fatalf("cancelled ride: %s %v", status, err)
	}
}

func TestDevComplete(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	b := e.pay1(p, e.mustRequest(p, r, 1))
	wantCode(t, e.svc.DevCompleteRide(e.ctx, p, r), "not_found")
	if err := e.svc.DevCompleteRide(e.ctx, d, r); err != nil {
		t.Fatal(err)
	}
	if e.get(p, b.ID).Status != "completed" {
		t.Fatal("not completed")
	}
	wantCode(t, e.svc.DevCompleteRide(e.ctx, d, r), "invalid_state")
}

func TestListsAndSubmitRefund(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r1 := e.ride(d, "instant", 3, 48*time.Hour)
	r2 := e.ride(d, "instant", 3, 24*time.Hour)
	b1 := e.pay1(p, e.mustRequest(p, r1, 1))
	b2 := e.mustRequest(p, r2, 1)
	up, err := e.svc.ListMine(e.ctx, p, "upcoming")
	if err != nil || len(up) != 2 || up[0].ID != b2.ID || up[1].ID != b1.ID {
		t.Fatalf("upcoming %v %d", err, len(up))
	}
	if _, err := e.svc.Cancel(e.ctx, p, b1.ID, nil); err != nil {
		t.Fatal(err)
	}
	cancelled, _ := e.svc.ListMine(e.ctx, p, "cancelled")
	if len(cancelled) != 1 || cancelled[0].ID != b1.ID {
		t.Fatal("cancelled tab")
	}
	_, err = e.svc.ListMine(e.ctx, p, "bogus")
	wantCode(t, err, "validation_error")

	rideList, err := e.svc.ListRide(e.ctx, d, r1)
	if err != nil || len(rideList) != 1 || rideList[0].Payment != nil {
		t.Fatalf("ride list %v", err)
	}
	_, err = e.svc.ListRide(e.ctx, p, r1)
	wantCode(t, err, "not_found")

	// submit_refund (dev gateway) marks the refund succeeded; running again changes nothing.
	var refundID uuid.UUID
	if err := e.pool.QueryRow(e.ctx, `SELECT id FROM refunds WHERE booking_id = $1`, b1.ID).Scan(&refundID); err != nil {
		t.Fatal(err)
	}
	job, _ := json.Marshal(map[string]uuid.UUID{"refund_id": refundID})
	for range 2 {
		if err := e.pay.SubmitRefund(e.ctx, job); err != nil {
			t.Fatal(err)
		}
	}
	if rf := e.refunds(b1.ID); len(rf) != 1 || rf[0].status != "succeeded" {
		t.Fatalf("refund %+v", rf)
	}
}

func TestWebhookCapture(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	b := e.mustRequest(p, r, 1)
	body := fmt.Appendf(nil, `{"event":"payment.captured","payload":{"payment":{"entity":{"id":"pay_W1","order_id":%q,"amount":900,"currency":"INR","status":"captured"}}}}`, *b.Payment.GatewayOrderID)
	m := hmac.New(sha256.New, []byte("whsec"))
	m.Write(body)
	sig := hex.EncodeToString(m.Sum(nil))

	wantCode(t, e.pay.Webhook(e.ctx, body, "bad", "evt_1"), "bad_signature")
	for range 2 { // redelivery is a no-op
		if err := e.pay.Webhook(e.ctx, body, sig, "evt_1"); err != nil {
			t.Fatal(err)
		}
	}
	if got := e.get(p, b.ID); got.Status != "confirmed" {
		t.Fatalf("webhook capture: %s", got.Status)
	}
	var n int
	if err := e.pool.QueryRow(e.ctx, `SELECT count(*) FROM webhook_events WHERE processed_at IS NOT NULL`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("webhook events %d %v", n, err)
	}
	// A second, different capture on the same order is refunded as a duplicate.
	body2 := fmt.Appendf(nil, `{"event":"payment.captured","payload":{"payment":{"entity":{"id":"pay_W2","order_id":%q,"amount":900,"currency":"INR","status":"captured"}}}}`, *b.Payment.GatewayOrderID)
	m = hmac.New(sha256.New, []byte("whsec"))
	m.Write(body2)
	if err := e.pay.Webhook(e.ctx, body2, hex.EncodeToString(m.Sum(nil)), "evt_2"); err != nil {
		t.Fatal(err)
	}
	if rf := e.refunds(b.ID); len(rf) != 1 || rf[0].reason != "duplicate_capture" {
		t.Fatalf("duplicate refund %+v", rf)
	}
	if e.get(p, b.ID).Status != "confirmed" {
		t.Fatal("duplicate capture changed status")
	}
	e.invariant(r)
}

func TestHTTPRoutes(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	tokens := authn.NewTokens(strings.Repeat("k", 32))
	router := func(dev bool) http.Handler {
		mux := chi.NewRouter()
		mux.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			bookings.Mount(authed, bookings.NewHandler(e.svc), authn.RequireOnboarded(func(context.Context, uuid.UUID) (bool, error) { return true, nil }), dev)
		})
		return mux
	}(false)
	call := func(user uuid.UUID, method, path, key, body string) (int, map[string]any) {
		tok, _, _ := tokens.Issue(user, uuid.New())
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		if key != "" {
			req.Header.Set("Idempotency-Key", key)
		}
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return w.Code, out
	}
	path := "/rides/" + r.String() + "/bookings"
	if code, _ := call(p, "POST", path, "", `{"seats":1}`); code != 422 {
		t.Fatalf("missing key: %d", code)
	}
	code, b := call(p, "POST", path, "idem-key-1", `{"seats":1}`)
	if code != 201 {
		t.Fatalf("request: %d %v", code, b)
	}
	if code, _ := call(p, "POST", path, "idem-key-1", `{"seats":1}`); code != 200 {
		t.Fatalf("repeat: %d", code)
	}
	if code, _ := call(p, "POST", path, "idem-key-1", `{"seats":2}`); code != 409 {
		t.Fatalf("conflict: %d", code)
	}
	id := b["id"].(string)
	order := b["payment"].(map[string]any)["gateway_order_id"].(string)
	code, b = call(p, "POST", "/bookings/"+id+"/payment/verify", "", `{"razorpay_order_id":"`+order+`","razorpay_payment_id":"x","razorpay_signature":"dev"}`)
	if code != 200 || b["status"] != "confirmed" {
		t.Fatalf("verify: %d %v", code, b)
	}
	if code, b := call(d, "GET", path, "", ""); code != 200 || len(b["items"].([]any)) != 1 {
		t.Fatalf("driver list: %d", code)
	}
	if code, b := call(p, "GET", "/me/bookings?tab=upcoming", "", ""); code != 200 || len(b["items"].([]any)) != 1 {
		t.Fatalf("my list: %d", code)
	}
	if code, _ := call(d, "POST", "/dev/rides/"+r.String()+"/complete", "", ""); code != 404 {
		t.Fatalf("dev endpoint off: %d", code)
	}
	if code, b := call(p, "POST", "/bookings/"+id+"/cancel", "", ""); code != 200 || b["status"] != "cancelled" {
		t.Fatalf("cancel no body: %d %v", code, b)
	}
	if code, _ := call(d, "POST", "/rides/"+r.String()+"/cancel", "", `{"reason":"x"}`); code != 204 {
		t.Fatalf("ride cancel: %d", code)
	}
}

func TestCancelAfterDeparture(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, time.Hour)
	b := e.pay1(p, e.mustRequest(p, r, 1))
	e.clock = e.clock.Add(time.Hour)
	_, err := e.svc.Cancel(e.ctx, p, b.ID, nil)
	wantCode(t, err, "deadline_passed")
	wantCode(t, e.svc.CancelRide(e.ctx, d, r, nil), "deadline_passed")
	e.invariant(r)
}

// gatewayWithPayments is the dev gateway plus captures that only reconciliation can discover.
type gatewayWithPayments struct {
	payments.Dev
	byOrder map[string][]payments.Payment
	fetched map[string]int
}

func (g gatewayWithPayments) FetchOrderPayments(_ context.Context, orderID string) ([]payments.Payment, error) {
	g.fetched[orderID]++
	return g.byOrder[orderID], nil
}

func TestReconcile(t *testing.T) {
	e := newEnv(t)
	gw := gatewayWithPayments{Dev: payments.Dev{OrderAmount: payments.DevOrderAmount(e.pool)}, byOrder: map[string][]payments.Payment{}, fetched: map[string]int{}}
	pay := payments.NewService(payments.NewRepo(e.pool), gw, e.svc, "", slog.New(slog.NewTextHandler(io.Discard, nil)))
	d := e.user("Driver")

	// A paid booking, cancelled (terminal), then a second capture the webhook never delivered.
	p := e.user("P")
	paid := e.pay1(p, e.mustRequest(p, e.ride(d, "instant", 3, 48*time.Hour), 1))
	if _, err := e.svc.Cancel(e.ctx, p, paid.ID, nil); err != nil {
		t.Fatal(err)
	}
	paidOrder := *paid.Payment.GatewayOrderID
	gw.byOrder[paidOrder] = []payments.Payment{
		{ID: "dev_pay_" + paid.Payment.OrderID.String(), OrderID: paidOrder, AmountPaise: 900, Currency: "INR", Status: "captured"},
		{ID: "pay_extra", OrderID: paidOrder, AmountPaise: 900, Currency: "INR", Status: "captured"},
	}

	// 150 abandoned unpaid orders with low IDs, then a newer order whose capture was missed.
	e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
		SELECT ('00000000-0000-7000-8000-' || lpad(n::text, 12, '0'))::uuid, $1, $2, 1, 0, 900, 'expired', now() - interval '1 hour', 'old-' || n, 'h'
		FROM generate_series(1, 150) n`, paid.Ride.ID, p)
	e.exec(`INSERT INTO payment_orders (id, booking_id, payer_id, amount_paise, gateway_order_id, status)
		SELECT id, id, $1, 900, 'old_' || id, 'created' FROM bookings WHERE idempotency_key LIKE 'old-%'`, p)
	q := e.user("Q")
	missed := e.mustRequest(q, e.ride(d, "instant", 3, 48*time.Hour), 1)
	missedOrder := *missed.Payment.GatewayOrderID
	gw.byOrder[missedOrder] = []payments.Payment{{ID: "pay_missed", OrderID: missedOrder, AmountPaise: 900, Currency: "INR", Status: "captured"}}
	e.exec(`UPDATE bookings SET hold_expires_at = now() - interval '10 minutes' WHERE id IN ($1, $2)`, paid.ID, missed.ID)
	e.clock = e.clock.Add(11 * time.Minute)

	for range 2 { // a second run changes nothing
		if err := pay.Reconcile(e.ctx, nil); err != nil {
			t.Fatal(err)
		}
	}
	rf := e.refunds(paid.ID)
	if len(rf) != 2 || rf[0].reason != "passenger_cancelled" || rf[1].reason != "late_capture" {
		t.Fatalf("paid terminal order refunds %+v", rf)
	}
	if got := e.get(q, missed.ID); got.Status != "expired" || got.Refund == nil || got.Refund.Reason != "late_capture" {
		t.Fatalf("missed capture: %s %+v", got.Status, got.Refund)
	}
	if gw.fetched[missedOrder] != 2 || gw.fetched["old_00000000-0000-7000-8000-000000000150"] != 2 {
		t.Fatal("reconcile did not reach every order")
	}
}

func (e *env) count(sql string, args ...any) int {
	e.t.Helper()
	var n int
	if err := e.pool.QueryRow(e.ctx, sql, args...).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

func (e *env) setPickup(rideID uuid.UUID) {
	e.exec(`UPDATE rides SET pickup_name = 'HP Pump', pickup_address = 'FC Road', pickup_point = ST_GeogFromText('POINT(73.84 18.53)'),
		drop_name = 'Dadar', drop_address = 'Dadar East', drop_point = ST_GeogFromText('POINT(72.84 19.02)') WHERE id = $1`, rideID)
}

func TestFeeOffRequest(t *testing.T) {
	e := newEnvFee(t, false)
	d, p := e.user("Driver"), e.user("Pass")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	e.setPickup(r)

	b := e.mustRequest(p, r, 2)
	if b.Status != "confirmed" || b.ConfirmedAt == nil || b.HoldExpiresAt != nil || b.FeeTotalPaise != 0 || b.Payment != nil || b.Refund != nil {
		t.Fatalf("instant fee off %+v", b)
	}
	if b.Pickup == nil || b.Pickup.Name != "HP Pump" || b.Drop == nil || b.Ride.TripPhase != "not_started" || b.Ride.Vehicle.Plate == nil {
		t.Fatalf("confirmed passenger view %+v", b)
	}
	if e.seatsLeft(r) != 1 || e.jobs(bookings.JobExpireCheckout) != 0 ||
		e.count(`SELECT count(*) FROM payment_orders WHERE booking_id = $1`, b.ID) != 0 {
		t.Fatal("seats not taken, or checkout created")
	}
	e.invariant(r)
	_, err := e.svc.VerifyPayment(e.ctx, p, b.ID, bookings.VerifyBody{OrderID: "x", PaymentID: "x", Signature: "dev"})
	wantCode(t, err, "invalid_state")
	_, err = e.svc.VerifyPayment(e.ctx, d, b.ID, bookings.VerifyBody{OrderID: "x", PaymentID: "x", Signature: "dev"})
	wantCode(t, err, "not_found")
	_, err = e.request(p, r, 1)
	wantCode(t, err, "already_booked")

	// No unpaid-holds limit: three more rides booked in a row.
	for range 3 {
		e.mustRequest(p, e.ride(d, "instant", 3, 24*time.Hour), 1)
	}

	// Approval: pending with the deadline and its expiry job; pickup hidden until confirmed.
	ra := e.ride(d, "approval", 3, 10*time.Hour)
	e.setPickup(ra)
	pa := e.mustRequest(p, ra, 1)
	if pa.Status != "pending_approval" || pa.ApprovalExpiresAt == nil || !pa.ApprovalExpiresAt.Equal(e.clock.Add(5*time.Hour)) || pa.HoldExpiresAt != nil {
		t.Fatalf("approval fee off %+v", pa)
	}
	if pa.Pickup != nil || pa.Drop != nil {
		t.Fatal("pending passenger sees pickup")
	}
	if dv := e.get(d, pa.ID); dv.Pickup == nil || dv.Drop == nil {
		t.Fatal("driver does not see pickup")
	}
	if e.jobs(bookings.JobExpireApproval) != 1 || e.seatsLeft(ra) != 2 {
		t.Fatal("no expire_approval job or seats not taken")
	}
	// Approval rides refuse requests inside 5 h.
	_, err = e.request(p, e.ride(d, "approval", 3, 4*time.Hour), 1)
	wantCode(t, err, "booking_closed")
}

func TestFeeOffNoRefunds(t *testing.T) {
	e := newEnvFee(t, false)
	d, p, q, x := e.user("Driver"), e.user("P"), e.user("Q"), e.user("X")
	r := e.ride(d, "approval", 4, 48*time.Hour)
	b1, b2, b3 := e.mustRequest(p, r, 1), e.mustRequest(q, r, 1), e.mustRequest(x, r, 1)

	if got, err := e.svc.Decline(e.ctx, d, b1.ID); err != nil || got.Status != "declined" {
		t.Fatalf("decline: %v", err)
	}
	if got, err := e.svc.Accept(e.ctx, d, b2.ID); err != nil || got.Status != "confirmed" {
		t.Fatalf("accept: %v", err)
	}
	if got, err := e.svc.Cancel(e.ctx, q, b2.ID, nil); err != nil || got.Status != "cancelled" {
		t.Fatalf("cancel: %v", err)
	}
	e.clock = e.clock.Add(13 * time.Hour)
	if err := e.svc.ExpireApproval(e.ctx, bookingJob(b3.ID)); err != nil {
		t.Fatal(err)
	}
	if e.get(x, b3.ID).Status != "expired" {
		t.Fatal("not expired")
	}
	r2 := e.ride(d, "instant", 3, 48*time.Hour)
	b4 := e.mustRequest(p, r2, 1)
	if err := e.svc.CancelRide(e.ctx, d, r2, nil); err != nil {
		t.Fatal(err)
	}
	if got := e.get(p, b4.ID); got.Status != "cancelled" || got.Refund != nil {
		t.Fatalf("ride cancel: %+v", got)
	}
	if n := e.count(`SELECT count(*) FROM refunds`); n != 0 || e.jobs(bookings.JobSubmitRefund) != 0 {
		t.Fatalf("refunds created with the fee off: %d", n)
	}
	ev := e.hub.take()
	if len(ev) != 1 || ev[0].ev.TripPhase != "cancelled" || !hasUser(ev[0].users, p) || hasUser(ev[0].users, q) {
		t.Fatalf("cancel ride_trip %+v", ev)
	}
	e.invariant(r)
	e.invariant(r2)
}

// Fee on, but the ride was published with the fee off (fee_paise 0): books like fee off.
func TestZeroFeeRideWithFeeOn(t *testing.T) {
	e := newEnv(t)
	d, p, q := e.user("Driver"), e.user("P"), e.user("Q")
	r := e.ride(d, "instant", 3, 24*time.Hour)
	ra := e.ride(d, "approval", 3, 48*time.Hour)
	e.exec(`UPDATE rides SET fee_paise = 0 WHERE id IN ($1, $2)`, r, ra)

	b := e.mustRequest(p, r, 1)
	if b.Status != "confirmed" || b.HoldExpiresAt != nil || b.FeeTotalPaise != 0 || b.Payment != nil {
		t.Fatalf("zero-fee instant %+v", b)
	}
	pa := e.mustRequest(q, ra, 1)
	if pa.Status != "pending_approval" || pa.ApprovalExpiresAt == nil || pa.HoldExpiresAt != nil || pa.Payment != nil {
		t.Fatalf("zero-fee approval %+v", pa)
	}
	if n := e.count(`SELECT count(*) FROM payment_orders WHERE booking_id IN ($1, $2)`, b.ID, pa.ID); n != 0 || e.jobs(bookings.JobExpireCheckout) != 0 {
		t.Fatalf("checkout created: %d orders", n)
	}
	_, err := e.svc.VerifyPayment(e.ctx, p, b.ID, bookings.VerifyBody{OrderID: "x", PaymentID: "x", Signature: "dev"})
	wantCode(t, err, "invalid_state")
	// A ride with a fee still goes through checkout.
	if got := e.mustRequest(p, e.ride(d, "instant", 3, 24*time.Hour), 1); got.Status != "awaiting_payment" || got.Payment == nil {
		t.Fatalf("fee ride %+v", got)
	}
	e.invariant(r)
	e.invariant(ra)
}

// A booking paid with the fee on keeps its refund after the switch is turned off.
func TestRefundAfterSwitchOff(t *testing.T) {
	e := newEnv(t)
	d, p := e.user("Driver"), e.user("P")
	r := e.ride(d, "approval", 3, 48*time.Hour)
	b := e.pay1(p, e.mustRequest(p, r, 2))
	if b.Status != "pending_approval" || b.FeeTotalPaise != 1800 {
		t.Fatalf("paid request %+v", b)
	}
	off := bookings.NewService(bookings.NewRepo(e.pool), payments.Dev{OrderAmount: payments.DevOrderAmount(e.pool)}, "https://cdn.test", false, fakeRides{}, nil)
	off.Now = func() time.Time { return e.clock }
	got, err := off.Decline(e.ctx, d, b.ID)
	if err != nil || got.Status != "declined" {
		t.Fatalf("decline after switch off: %v", err)
	}
	if rf := e.refunds(b.ID); len(rf) != 1 || rf[0].reason != "declined" || rf[0].amount != 1800 {
		t.Fatalf("refund after switch off %+v", rf)
	}
	e.invariant(r)
}

func hasUser(us []uuid.UUID, u uuid.UUID) bool {
	for _, x := range us {
		if x == u {
			return true
		}
	}
	return false
}

func TestStartAndEnd(t *testing.T) {
	e := newEnv(t) // fee on: start closes paid requests with a refund and expires unpaid holds
	d, p, q, x, o := e.user("Driver"), e.user("P"), e.user("Q"), e.user("X"), e.user("Other")
	r := e.ride(d, "instant", 4, 2*time.Hour)

	_, err := e.svc.StartRide(e.ctx, d, r)
	wantCode(t, err, "too_early")
	e.clock = e.clock.Add(90 * time.Minute) // 30 min before departure
	_, err = e.svc.StartRide(e.ctx, d, r)
	wantCode(t, err, "no_confirmed_bookings")
	_, err = e.svc.EndRide(e.ctx, d, r)
	wantCode(t, err, "invalid_state")

	confirmed := e.pay1(p, e.mustRequest(p, r, 1))
	unpaid := e.mustRequest(q, r, 1)
	_, err = e.svc.StartRide(e.ctx, o, r)
	wantCode(t, err, "not_found")
	_, err = e.svc.StartRide(e.ctx, p, r)
	wantCode(t, err, "not_found")

	// An approval ride: start closes the paid pending request with a full refund.
	e.clock = e.clock.Add(-6 * time.Hour) // requested 6 h before; it departs 30 min after we return
	ra := e.ride(d, "approval", 3, 30*time.Minute+6*time.Hour)
	pend := e.pay1(x, e.mustRequest(x, ra, 1))
	acc := e.pay1(p, e.mustRequest(p, ra, 1))
	if _, err := e.svc.Accept(e.ctx, d, acc.ID); err != nil {
		t.Fatal(err)
	}
	e.clock = e.clock.Add(6 * time.Hour)
	if _, err := e.svc.StartRide(e.ctx, d, ra); err != nil {
		t.Fatal(err)
	}
	if got := e.get(x, pend.ID); got.Status != "expired" || got.Refund == nil || got.Refund.Reason != "expired" || got.Refund.AmountPaise != 900 {
		t.Fatalf("pending at start: %s %+v", got.Status, got.Refund)
	}
	e.invariant(ra)
	e.hub.take()

	if _, err := e.svc.StartRide(e.ctx, d, r); err != nil {
		t.Fatal(err)
	}
	var status string
	var started, heading *time.Time
	if err := e.pool.QueryRow(e.ctx, `SELECT status, started_at, heading_at FROM rides WHERE id = $1`, r).Scan(&status, &started, &heading); err != nil {
		t.Fatal(err)
	}
	if status != "in_progress" || started == nil || heading == nil {
		t.Fatalf("after start: %s %v %v", status, started, heading)
	}
	if got := e.get(q, unpaid.ID); got.Status != "expired" || len(e.refunds(unpaid.ID)) != 0 {
		t.Fatalf("unpaid hold at start: %s", got.Status)
	}
	if got := e.get(p, confirmed.ID); got.Status != "confirmed" || got.Ride.TripPhase != "in_progress" {
		t.Fatalf("confirmed at start: %s %s", got.Status, got.Ride.TripPhase)
	}
	e.invariant(r)
	ev := e.hub.take()
	if len(ev) != 1 || ev[0].ev.Type != "ride_trip" || ev[0].ev.TripPhase != "in_progress" || ev[0].ev.RideID != r ||
		!hasUser(ev[0].users, p) || !hasUser(ev[0].users, d) || hasUser(ev[0].users, q) || hasUser(ev[0].users, o) {
		t.Fatalf("start ride_trip %+v", ev)
	}
	if _, err := e.svc.StartRide(e.ctx, d, r); err != nil {
		t.Fatalf("repeat start: %v", err)
	}
	if len(e.hub.take()) != 0 {
		t.Fatal("repeat start published again")
	}
	_, err = e.request(o, r, 1)
	wantCode(t, err, "booking_closed")
	err = e.svc.CancelRide(e.ctx, d, r, nil)
	wantCode(t, err, "invalid_state")

	_, err = e.svc.EndRide(e.ctx, p, r)
	wantCode(t, err, "not_found")
	if _, err := e.svc.EndRide(e.ctx, d, r); err != nil {
		t.Fatal(err)
	}
	got := e.get(p, confirmed.ID)
	if got.Status != "completed" || got.ClosedAt == nil || !got.CanRate || got.Ride.Status != "completed" || got.Ride.TripPhase != "completed" {
		t.Fatalf("after end: %+v", got)
	}
	ev = e.hub.take()
	if len(ev) != 1 || ev[0].ev.TripPhase != "completed" || !hasUser(ev[0].users, p) || hasUser(ev[0].users, q) {
		t.Fatalf("end ride_trip %+v", ev)
	}
	if _, err := e.svc.EndRide(e.ctx, d, r); err != nil {
		t.Fatalf("repeat end: %v", err)
	}
	_, err = e.svc.StartRide(e.ctx, d, r)
	wantCode(t, err, "invalid_state")
	// The fallback job leaves an ended ride alone.
	if err := e.svc.CompleteRideJob(e.ctx, json.RawMessage(fmt.Sprintf(`{"ride_id":%q}`, r))); err != nil {
		t.Fatal(err)
	}
	if n := e.count(`SELECT count(*) FROM jobs WHERE kind = $1 AND payload->>'user_id' = $2 AND payload->>'title' IN ('Trip started', 'Trip ended')`,
		bookings.JobSendPush, p.String()); n != 3 {
		t.Fatalf("trip pushes to passenger: %d", n)
	}
}
