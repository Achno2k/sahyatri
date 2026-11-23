package bookings

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/Achno2k/sahyatri/backend/internal/payments"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

const (
	holdTTL         = 10 * time.Minute
	approvalCutoff  = rides.ApprovalCutoff // approval rides close, and approvals expire, this long before departure
	approvalTTL     = 12 * time.Hour
	fullRefundUntil = 5 * time.Hour // passenger cancel this long or more before departure: full refund
	rateWindow      = 7 * 24 * time.Hour
	completeAfter   = time.Hour        // ride completes at depart_at + duration_s + this
	startWindow     = 30 * time.Minute // the driver can start the trip this long before departure

	JobExpireCheckout = "expire_checkout"
	JobExpireApproval = "expire_approval"
	JobCompleteRide   = "complete_ride"
	JobSubmitRefund   = "submit_refund"
	JobSendPush       = "send_push"
)

// Service is what the HTTP handlers need.
type Service interface {
	Request(ctx context.Context, caller, rideID uuid.UUID, idemKey string, seats int) (Booking, bool, error)
	Get(ctx context.Context, caller, id uuid.UUID) (Booking, error)
	ListMine(ctx context.Context, caller uuid.UUID, tab string) ([]Booking, error)
	ListRide(ctx context.Context, caller, rideID uuid.UUID) ([]Booking, error)
	VerifyPayment(ctx context.Context, caller, id uuid.UUID, body VerifyBody) (Booking, error)
	Accept(ctx context.Context, caller, id uuid.UUID) (Booking, error)
	Decline(ctx context.Context, caller, id uuid.UUID) (Booking, error)
	Cancel(ctx context.Context, caller, id uuid.UUID, reason *string) (Booking, error)
	CancelRide(ctx context.Context, caller, rideID uuid.UUID, reason *string) error
	DevCompleteRide(ctx context.Context, caller, rideID uuid.UUID) error
	StartRide(ctx context.Context, caller, rideID uuid.UUID) (rides.Ride, error)
	EndRide(ctx context.Context, caller, rideID uuid.UUID) (rides.Ride, error)
}

// RideGetter returns the Ride schema as the caller may see it (rides.Service).
type RideGetter interface {
	Get(ctx context.Context, userID, rideID uuid.UUID) (rides.Ride, error)
}

// Publisher fans a WebSocket frame out to users (chat.Hub).
type Publisher interface {
	Publish(v any, userIDs ...uuid.UUID)
}

// Svc implements Service, the capture path shared with the webhook, and the booking job handlers.
type Svc struct {
	repo       Repo
	gw         payments.Gateway
	photoBase  string
	feeEnabled bool // BOOKING_FEE_ENABLED: new bookings go through checkout
	rides      RideGetter
	hub        Publisher
	Now        func() time.Time
}

func NewService(repo Repo, gw payments.Gateway, photoBaseURL string, feeEnabled bool, rides RideGetter, hub Publisher) *Svc {
	return &Svc{repo: repo, gw: gw, photoBase: photoBaseURL, feeEnabled: feeEnabled, rides: rides, hub: hub, Now: time.Now}
}

type ride = dbq.LockRideForBookingRow

func (s *Svc) now() time.Time { return s.Now().UTC() }

func earliest(a, b time.Time) time.Time {
	if b.Before(a) {
		return b
	}
	return a
}

func requestHash(rideID uuid.UUID, seats int) string {
	h := sha256.Sum256(fmt.Appendf(nil, "%s|%d", rideID, seats))
	return hex.EncodeToString(h[:])
}

// Request takes the seats. Fee on: holds them and creates the payment order (LLD: (none) -> awaiting_payment).
// Fee off, or a ride with no fee (published while it was off): no checkout; the booking starts in
// pending_approval or confirmed.
func (s *Svc) Request(ctx context.Context, caller, rideID uuid.UUID, idemKey string, seats int) (Booking, bool, error) {
	hash := requestHash(rideID, seats)
	var id uuid.UUID
	created := false
	err := s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		if err := q.LockPassengerForBooking(ctx, caller); err != nil {
			return err
		}
		prev, err := q.GetBookingByIdemKey(ctx, dbq.GetBookingByIdemKeyParams{PassengerID: caller, IdempotencyKey: idemKey})
		if err == nil {
			if prev.RequestHash != hash {
				return errIdempotency
			}
			id = prev.ID
			return nil
		} else if !db.IsNoRows(err) {
			return err
		}

		r, err := q.LockRideForBooking(ctx, rideID)
		if db.IsNoRows(err) {
			return httpx.ErrNotFound
		} else if err != nil {
			return err
		}
		if r.DriverID == caller {
			return errOwnRide
		}
		now := s.now()
		closeAt := rides.BookableUntil(r.BookingMode, r.DepartAt)
		if !rides.Bookable(r.Status, r.BookingMode, r.DepartAt, now) {
			return errBookingClosed
		}
		live, err := q.HasLiveBooking(ctx, dbq.HasLiveBookingParams{RideID: rideID, PassengerID: caller})
		if err != nil {
			return err
		}
		if live {
			return errAlreadyBooked
		}
		checkout := s.feeEnabled && r.FeePaise > 0 // never a 0-paise order
		if checkout {
			holds, err := q.CountUnpaidHolds(ctx, caller)
			if err != nil {
				return err
			}
			if holds >= 2 {
				return errTooManyHolds
			}
		}
		if int32(seats) > r.SeatsLeft {
			return errSeatsUnavailable
		}

		in := dbq.InsertBookingParams{
			ID: uuid.Must(uuid.NewV7()), RideID: rideID, PassengerID: caller, Seats: int32(seats),
			SeatPricePaise: r.PricePaise, IdempotencyKey: idemKey, RequestHash: hash,
		}
		switch {
		case checkout:
			hold := earliest(now.Add(holdTTL), closeAt)
			in.Status, in.HoldExpiresAt, in.FeeTotalPaise = dbq.BookingStatusAwaitingPayment, &hold, r.FeePaise*int32(seats)
		case r.BookingMode == dbq.BookingModeInstant:
			in.Status, in.ConfirmedAt = dbq.BookingStatusConfirmed, &now
		default:
			exp := earliest(now.Add(approvalTTL), r.DepartAt.Add(-approvalCutoff))
			in.Status, in.ApprovalExpiresAt = dbq.BookingStatusPendingApproval, &exp
		}
		b, err := q.InsertBooking(ctx, in)
		if err != nil {
			return err
		}
		if err := q.AdjustRideSeats(ctx, dbq.AdjustRideSeatsParams{ID: rideID, Delta: -int32(seats)}); err != nil {
			return err
		}
		id, created = b.ID, true
		switch b.Status {
		case dbq.BookingStatusAwaitingPayment:
			if _, err := q.InsertPaymentOrder(ctx, dbq.InsertPaymentOrderParams{
				ID: uuid.Must(uuid.NewV7()), BookingID: b.ID, PayerID: caller, AmountPaise: b.FeeTotalPaise,
			}); err != nil {
				return err
			}
			return jobs.Enqueue(ctx, tx, JobExpireCheckout, bookingPayload{b.ID}, *b.HoldExpiresAt)
		case dbq.BookingStatusPendingApproval:
			if err := s.push(ctx, tx, r.DriverID, "New seat request", "A passenger is waiting for your approval.", b.ID); err != nil {
				return err
			}
			return jobs.Enqueue(ctx, tx, JobExpireApproval, bookingPayload{b.ID}, *b.ApprovalExpiresAt)
		}
		return nil
	})
	if err != nil {
		return Booking{}, false, err
	}
	b, err := s.viewEnsuringOrder(ctx, caller, id)
	return b, created, err
}

// viewEnsuringOrder creates the gateway order if an earlier attempt did not (outside any transaction:
// the payment_orders row is already committed as `creating` with our ID as the gateway receipt).
func (s *Svc) viewEnsuringOrder(ctx context.Context, caller, id uuid.UUID) (Booking, error) {
	b, err := s.view(ctx, caller, id)
	if err != nil || b.Status != string(dbq.BookingStatusAwaitingPayment) || b.Payment == nil || b.Payment.Status != string(dbq.PaymentOrderStatusCreating) {
		return b, err
	}
	gid, err := s.gw.CreateOrder(ctx, b.Payment.OrderID.String(), int(b.Payment.AmountPaise), b.Payment.Currency)
	if err != nil {
		return Booking{}, fmt.Errorf("create gateway order: %w", err)
	}
	if err := s.repo.Q().SetPaymentOrderCreated(ctx, dbq.SetPaymentOrderCreatedParams{ID: b.Payment.OrderID, GatewayOrderID: &gid}); err != nil {
		return Booking{}, err
	}
	return s.view(ctx, caller, id)
}

func (s *Svc) Get(ctx context.Context, caller, id uuid.UUID) (Booking, error) {
	return s.viewEnsuringOrder(ctx, caller, id)
}

var tabs = map[string]struct {
	statuses []string
	asc      bool
}{
	"upcoming":  {[]string{"awaiting_payment", "pending_approval", "confirmed"}, true},
	"past":      {[]string{"completed"}, false},
	"cancelled": {[]string{"cancelled", "declined", "expired"}, false},
}

func (s *Svc) ListMine(ctx context.Context, caller uuid.UUID, tab string) ([]Booking, error) {
	t, ok := tabs[tab]
	if !ok {
		return nil, httpx.Invalid("tab", "must be upcoming, past or cancelled")
	}
	ids, err := s.repo.Q().ListPassengerBookingIDs(ctx, dbq.ListPassengerBookingIDsParams{PassengerID: caller, Statuses: t.statuses, Ascending: t.asc})
	if err != nil {
		return nil, err
	}
	return s.views(ctx, caller, ids)
}

func (s *Svc) ListRide(ctx context.Context, caller, rideID uuid.UUID) ([]Booking, error) {
	q := s.repo.Q()
	driver, err := q.GetRideDriverForBooking(ctx, rideID)
	if db.IsNoRows(err) || (err == nil && driver != caller) {
		return nil, httpx.ErrNotFound
	} else if err != nil {
		return nil, err
	}
	ids, err := q.ListRideBookingIDs(ctx, rideID)
	if err != nil {
		return nil, err
	}
	return s.views(ctx, caller, ids)
}

// VerifyPayment checks the checkout result against our stored order and the gateway, then captures.
func (s *Svc) VerifyPayment(ctx context.Context, caller, id uuid.UUID, body VerifyBody) (Booking, error) {
	o, err := s.repo.Q().GetPaymentOrderByBooking(ctx, id)
	if db.IsNoRows(err) {
		// Booked with the fee off: nothing to pay. Only its passenger learns that.
		if b, verr := s.view(ctx, caller, id); verr == nil && b.Passenger.ID == caller {
			return Booking{}, errInvalidState
		}
		return Booking{}, httpx.ErrNotFound
	}
	if err == nil && o.PayerID != caller {
		return Booking{}, httpx.ErrNotFound
	} else if err != nil {
		return Booking{}, err
	}
	if o.GatewayOrderID == nil || body.OrderID != *o.GatewayOrderID {
		return Booking{}, errPaymentInvalid
	}
	paymentID := body.PaymentID
	if s.gw.DevMode() {
		// Contract: dev ignores the client's payment ID; one server ID per order keeps retries idempotent.
		paymentID = "dev_pay_" + o.ID.String()
	}
	if !s.gw.VerifySignature(*o.GatewayOrderID, paymentID, body.Signature) {
		return Booking{}, errPaymentInvalid
	}
	p, err := s.gw.FetchPayment(ctx, paymentID, *o.GatewayOrderID)
	if errors.Is(err, payments.ErrNotFound) {
		return Booking{}, errPaymentInvalid
	} else if err != nil {
		return Booking{}, err
	}
	if err := s.Capture(ctx, id, p); err != nil {
		return Booking{}, err
	}
	return s.view(ctx, caller, id)
}

// Capture applies a captured gateway payment to a booking. Verify and the webhook both call it;
// delivering the same payment again changes nothing.
func (s *Svc) Capture(ctx context.Context, bookingID uuid.UUID, p payments.Payment) error {
	if p.Status != "captured" {
		return errPaymentInvalid
	}
	return s.inBooking(ctx, bookingID, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		o, err := q.GetPaymentOrderByBooking(ctx, b.ID)
		if err != nil {
			return err
		}
		if o.GatewayOrderID == nil || *o.GatewayOrderID != p.OrderID || int32(p.AmountPaise) != o.AmountPaise || p.Currency != o.Currency {
			return errPaymentInvalid
		}
		now := s.now()
		pa, err := q.InsertCapturedAttempt(ctx, dbq.InsertCapturedAttemptParams{
			ID: uuid.Must(uuid.NewV7()), OrderID: o.ID, GatewayPaymentID: p.ID, AmountPaise: int32(p.AmountPaise), CapturedAt: &now,
		})
		if db.IsNoRows(err) {
			return nil // already applied
		} else if err != nil {
			return err
		}
		if err := q.SetPaymentOrderPaid(ctx, o.ID); err != nil {
			return err
		}

		switch {
		case b.Status == dbq.BookingStatusAwaitingPayment && r.Status == dbq.RideStatusScheduled && b.HoldExpiresAt != nil && now.Before(*b.HoldExpiresAt):
			if r.BookingMode == dbq.BookingModeInstant {
				return q.SetBookingPaid(ctx, dbq.SetBookingPaidParams{ID: b.ID, Status: dbq.BookingStatusConfirmed, At: now, ConfirmedAt: &now})
			}
			exp := earliest(now.Add(approvalTTL), r.DepartAt.Add(-approvalCutoff))
			if err := q.SetBookingPaid(ctx, dbq.SetBookingPaidParams{ID: b.ID, Status: dbq.BookingStatusPendingApproval, At: now, ApprovalExpiresAt: &exp}); err != nil {
				return err
			}
			if err := s.push(ctx, tx, r.DriverID, "New seat request", "A passenger paid and is waiting for your approval.", b.ID); err != nil {
				return err
			}
			return jobs.Enqueue(ctx, tx, JobExpireApproval, bookingPayload{b.ID}, exp)
		case b.Status == dbq.BookingStatusAwaitingPayment: // hold passed or ride no longer open
			if err := s.close(ctx, q, b, dbq.BookingStatusExpired, dbq.NullBookingActor{}, nil); err != nil {
				return err
			}
			return s.refundAttempt(ctx, tx, q, b.ID, pa, pa.AmountPaise, dbq.RefundReasonLateCapture)
		case b.Status == dbq.BookingStatusPendingApproval || b.Status == dbq.BookingStatusConfirmed || b.Status == dbq.BookingStatusCompleted:
			return s.refundAttempt(ctx, tx, q, b.ID, pa, pa.AmountPaise, dbq.RefundReasonDuplicateCapture)
		default: // expired, declined, cancelled: terminal, never revives
			return s.refundAttempt(ctx, tx, q, b.ID, pa, pa.AmountPaise, dbq.RefundReasonLateCapture)
		}
	})
}

func (s *Svc) Accept(ctx context.Context, caller, id uuid.UUID) (Booking, error) {
	err := s.inBooking(ctx, id, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		if r.DriverID != caller {
			return httpx.ErrNotFound
		}
		if b.Status != dbq.BookingStatusPendingApproval || r.Status != dbq.RideStatusScheduled {
			return errInvalidState
		}
		now := s.now()
		if !now.Before(*b.ApprovalExpiresAt) {
			return errDeadlinePassed
		}
		if err := q.SetBookingConfirmed(ctx, dbq.SetBookingConfirmedParams{ID: b.ID, ConfirmedAt: &now}); err != nil {
			return err
		}
		return s.push(ctx, tx, b.PassengerID, "Booking confirmed", "The driver accepted your request.", b.ID)
	})
	if err != nil {
		return Booking{}, err
	}
	return s.view(ctx, caller, id)
}

func (s *Svc) Decline(ctx context.Context, caller, id uuid.UUID) (Booking, error) {
	err := s.inBooking(ctx, id, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		if r.DriverID != caller {
			return httpx.ErrNotFound
		}
		if b.Status != dbq.BookingStatusPendingApproval {
			return errInvalidState
		}
		if !s.now().Before(*b.ApprovalExpiresAt) {
			return errDeadlinePassed
		}
		if err := s.close(ctx, q, b, dbq.BookingStatusDeclined, dbq.NullBookingActor{}, nil); err != nil {
			return err
		}
		refunded, err := s.refundFunding(ctx, tx, q, b.ID, b.FeeTotalPaise, dbq.RefundReasonDeclined)
		if err != nil {
			return err
		}
		return s.push(ctx, tx, b.PassengerID, "Request declined", "The driver declined your request."+refundNote(refunded), b.ID)
	})
	if err != nil {
		return Booking{}, err
	}
	return s.view(ctx, caller, id)
}

// Cancel is the passenger cancelling their own booking.
func (s *Svc) Cancel(ctx context.Context, caller, id uuid.UUID, reason *string) (Booking, error) {
	err := s.inBooking(ctx, id, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		if b.PassengerID != caller {
			return httpx.ErrNotFound
		}
		if r.Status != dbq.RideStatusScheduled {
			return errInvalidState
		}
		if !s.now().Before(r.DepartAt) {
			return errDeadlinePassed
		}
		by := dbq.NullBookingActor{BookingActor: dbq.BookingActorPassenger, Valid: true}
		refund := b.FeeTotalPaise
		switch b.Status {
		case dbq.BookingStatusAwaitingPayment:
			refund = 0 // nothing paid; a capture arriving later is refunded as late_capture
		case dbq.BookingStatusPendingApproval:
		case dbq.BookingStatusConfirmed:
			if r.DepartAt.Sub(s.now()) < fullRefundUntil {
				refund = b.FeeTotalPaise / 2
			}
		default:
			return errInvalidState
		}
		if err := s.close(ctx, q, b, dbq.BookingStatusCancelled, by, reason); err != nil {
			return err
		}
		if _, err := s.refundFunding(ctx, tx, q, b.ID, refund, dbq.RefundReasonPassengerCancelled); err != nil {
			return err
		}
		if b.Status == dbq.BookingStatusAwaitingPayment {
			return nil
		}
		return s.push(ctx, tx, r.DriverID, "Booking cancelled", "A passenger cancelled their booking.", b.ID)
	})
	if err != nil {
		return Booking{}, err
	}
	return s.view(ctx, caller, id)
}

// CancelRide is the driver cancelling their ride: every live booking closes, with a full refund when it was paid.
func (s *Svc) CancelRide(ctx context.Context, caller, rideID uuid.UUID, reason *string) error {
	var closed []uuid.UUID
	var at time.Time
	err := s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		closed = nil
		r, err := q.LockRideForBooking(ctx, rideID)
		if db.IsNoRows(err) || (err == nil && r.DriverID != caller) {
			return httpx.ErrNotFound
		} else if err != nil {
			return err
		}
		if r.Status != dbq.RideStatusScheduled {
			return errInvalidState
		}
		if !s.now().Before(r.DepartAt) {
			return errDeadlinePassed
		}
		live, err := q.LockLiveRideBookings(ctx, rideID)
		if err != nil {
			return err
		}
		by := dbq.NullBookingActor{BookingActor: dbq.BookingActorDriver, Valid: true}
		for _, b := range live {
			if err := s.close(ctx, q, b, dbq.BookingStatusCancelled, by, reason); err != nil {
				return err
			}
			closed = append(closed, b.PassengerID)
			if b.Status == dbq.BookingStatusAwaitingPayment {
				continue
			}
			refunded, err := s.refundFunding(ctx, tx, q, b.ID, b.FeeTotalPaise, dbq.RefundReasonDriverCancelled)
			if err != nil {
				return err
			}
			if err := s.push(ctx, tx, b.PassengerID, "Ride cancelled", "The driver cancelled the ride."+refundNote(refunded), b.ID); err != nil {
				return err
			}
		}
		at = s.now()
		return q.CancelRide(ctx, dbq.CancelRideParams{ID: rideID, CancelledAt: &at})
	})
	if err != nil {
		return err
	}
	s.publishTrip(rideID, rides.PhaseCancelled, at, append(closed, caller))
	return nil
}

// StartRide is the driver starting the trip: scheduled -> in_progress. Requests still open on the ride
// close as at departure. A repeat on an in_progress ride changes nothing.
func (s *Svc) StartRide(ctx context.Context, caller, rideID uuid.UUID) (rides.Ride, error) {
	var notify []uuid.UUID
	var at time.Time
	err := s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		notify = nil
		r, err := s.lockDriverRide(ctx, q, caller, rideID)
		if err != nil {
			return err
		}
		switch r.Status {
		case dbq.RideStatusInProgress:
			return nil
		case dbq.RideStatusScheduled:
		default:
			return errInvalidState
		}
		at = s.now()
		if at.Before(r.DepartAt.Add(-startWindow)) {
			return errTooEarly
		}
		live, err := q.LockLiveRideBookings(ctx, rideID)
		if err != nil {
			return err
		}
		var confirmed []dbq.Booking
		for _, b := range live {
			if b.Status == dbq.BookingStatusConfirmed {
				confirmed = append(confirmed, b)
			}
		}
		if len(confirmed) == 0 {
			return errNoConfirmed
		}
		for _, b := range live {
			if b.Status == dbq.BookingStatusConfirmed {
				continue
			}
			// As at departure: an unpaid hold just expires; a pending request expires with a refund when paid.
			if err := s.close(ctx, q, b, dbq.BookingStatusExpired, dbq.NullBookingActor{}, nil); err != nil {
				return err
			}
			if b.Status == dbq.BookingStatusAwaitingPayment {
				continue
			}
			refunded, err := s.refundFunding(ctx, tx, q, b.ID, b.FeeTotalPaise, dbq.RefundReasonExpired)
			if err != nil {
				return err
			}
			if err := s.push(ctx, tx, b.PassengerID, "Request expired", "The ride has started."+refundNote(refunded), b.ID); err != nil {
				return err
			}
		}
		if err := q.StartRide(ctx, dbq.StartRideParams{ID: rideID, At: at}); err != nil {
			return err
		}
		for _, b := range confirmed {
			if err := s.push(ctx, tx, b.PassengerID, "Trip started", "Your driver has started the trip.", b.ID); err != nil {
				return err
			}
			notify = append(notify, b.PassengerID)
		}
		notify = append(notify, caller)
		return nil
	})
	if err != nil {
		return rides.Ride{}, err
	}
	s.publishTrip(rideID, rides.PhaseInProgress, at, notify)
	return s.rides.Get(ctx, caller, rideID)
}

// EndRide is the driver ending the trip: in_progress -> completed, the same completion as the
// complete_ride job. A repeat on a completed ride changes nothing.
func (s *Svc) EndRide(ctx context.Context, caller, rideID uuid.UUID) (rides.Ride, error) {
	var notify []uuid.UUID
	var at time.Time
	err := s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		notify = nil
		r, err := s.lockDriverRide(ctx, q, caller, rideID)
		if err != nil {
			return err
		}
		switch r.Status {
		case dbq.RideStatusCompleted:
			return nil
		case dbq.RideStatusInProgress:
		default:
			return errInvalidState
		}
		at = s.now()
		bs, err := s.finishRide(ctx, q, rideID, at)
		if err != nil {
			return err
		}
		for _, b := range bs {
			if err := s.push(ctx, tx, b.PassengerID, "Trip ended", "You have arrived. Rate your trip.", b.ID); err != nil {
				return err
			}
			notify = append(notify, b.PassengerID)
		}
		notify = append(notify, caller)
		return nil
	})
	if err != nil {
		return rides.Ride{}, err
	}
	s.publishTrip(rideID, rides.PhaseCompleted, at, notify)
	return s.rides.Get(ctx, caller, rideID)
}

// lockDriverRide locks the ride for a driver action; anyone but its driver gets 404.
func (s *Svc) lockDriverRide(ctx context.Context, q *dbq.Queries, caller, rideID uuid.UUID) (ride, error) {
	r, err := q.LockRideForBooking(ctx, rideID)
	if db.IsNoRows(err) || (err == nil && r.DriverID != caller) {
		return ride{}, httpx.ErrNotFound
	}
	return r, err
}

// finishRide completes the ride and its confirmed bookings (end and the complete_ride job share it).
// It returns the bookings it completed. Caller holds the ride lock.
func (s *Svc) finishRide(ctx context.Context, q *dbq.Queries, rideID uuid.UUID, now time.Time) ([]dbq.ListConfirmedRideBookingsRow, error) {
	bs, err := q.ListConfirmedRideBookings(ctx, rideID)
	if err != nil {
		return nil, err
	}
	if err := q.CompleteRide(ctx, dbq.CompleteRideParams{ID: rideID, CompletedAt: &now}); err != nil {
		return nil, err
	}
	return bs, q.CompleteRideBookings(ctx, dbq.CompleteRideBookingsParams{RideID: rideID, ClosedAt: &now})
}

// RideTripEvent is the WsRideTrip frame.
type RideTripEvent struct {
	Type      string    `json:"type"`
	RideID    uuid.UUID `json:"ride_id"`
	TripPhase string    `json:"trip_phase"`
	At        time.Time `json:"at"`
}

// publishTrip sends ride_trip after the change committed. A zero at means nothing changed.
func (s *Svc) publishTrip(rideID uuid.UUID, phase string, at time.Time, users []uuid.UUID) {
	if s.hub == nil || at.IsZero() || len(users) == 0 {
		return
	}
	s.hub.Publish(RideTripEvent{Type: "ride_trip", RideID: rideID, TripPhase: phase, At: at}, users...)
}

func refundNote(refunded bool) string {
	if refunded {
		return " Your fee will be refunded."
	}
	return ""
}

func (s *Svc) DevCompleteRide(ctx context.Context, caller, rideID uuid.UUID) error {
	return s.completeRide(ctx, rideID, &caller)
}

// completeRide marks the ride and its confirmed bookings completed. With dev set, it is the
// dev endpoint: driver only, ignores the due time, and reports wrong states.
func (s *Svc) completeRide(ctx context.Context, rideID uuid.UUID, dev *uuid.UUID) error {
	var notify []uuid.UUID
	var at time.Time
	err := s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		notify, at = nil, time.Time{}
		r, err := q.LockRideForBooking(ctx, rideID)
		if db.IsNoRows(err) || (err == nil && dev != nil && r.DriverID != *dev) {
			if dev == nil {
				return nil
			}
			return httpx.ErrNotFound
		} else if err != nil {
			return err
		}
		if r.Status != dbq.RideStatusScheduled && r.Status != dbq.RideStatusInProgress {
			if dev == nil {
				return nil // cancelled or already completed
			}
			return errInvalidState
		}
		now := s.now()
		due := r.DepartAt.Add(time.Duration(r.DurationS)*time.Second + completeAfter)
		if dev == nil && now.Before(due) {
			return jobs.Enqueue(ctx, tx, JobCompleteRide, ridePayload{rideID}, due)
		}
		bs, err := s.finishRide(ctx, q, rideID, now)
		if err != nil {
			return err
		}
		for _, b := range bs {
			notify = append(notify, b.PassengerID)
		}
		notify, at = append(notify, r.DriverID), now
		return nil
	})
	if err != nil {
		return err
	}
	s.publishTrip(rideID, rides.PhaseCompleted, at, notify)
	return nil
}

type bookingPayload struct {
	BookingID uuid.UUID `json:"booking_id"`
}

type ridePayload struct {
	RideID uuid.UUID `json:"ride_id"`
}

var errNotDue = errors.New("not due yet") // the worker retries with backoff

// ExpireCheckout is the expire_checkout job: awaiting_payment -> expired once the hold passed.
func (s *Svc) ExpireCheckout(ctx context.Context, payload json.RawMessage) error {
	var p bookingPayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return err
	}
	return s.inBooking(ctx, p.BookingID, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		if b.Status != dbq.BookingStatusAwaitingPayment {
			return nil
		}
		if b.HoldExpiresAt != nil && s.now().Before(*b.HoldExpiresAt) {
			return errNotDue
		}
		return s.close(ctx, q, b, dbq.BookingStatusExpired, dbq.NullBookingActor{}, nil)
	})
}

// ExpireApproval is the expire_approval job: pending_approval -> expired with a full refund.
func (s *Svc) ExpireApproval(ctx context.Context, payload json.RawMessage) error {
	var p bookingPayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return err
	}
	return s.inBooking(ctx, p.BookingID, func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error {
		if b.Status != dbq.BookingStatusPendingApproval {
			return nil
		}
		if s.now().Before(*b.ApprovalExpiresAt) {
			return errNotDue
		}
		if err := s.close(ctx, q, b, dbq.BookingStatusExpired, dbq.NullBookingActor{}, nil); err != nil {
			return err
		}
		refunded, err := s.refundFunding(ctx, tx, q, b.ID, b.FeeTotalPaise, dbq.RefundReasonExpired)
		if err != nil {
			return err
		}
		return s.push(ctx, tx, b.PassengerID, "Request expired", "The driver did not respond in time."+refundNote(refunded), b.ID)
	})
}

// CompleteRideJob is the complete_ride job, payload {"ride_id"}. Idempotent.
func (s *Svc) CompleteRideJob(ctx context.Context, payload json.RawMessage) error {
	var p ridePayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return err
	}
	return s.completeRide(ctx, p.RideID, nil)
}

// inBooking runs fn in one transaction holding the ride row lock, then the booking row lock.
func (s *Svc) inBooking(ctx context.Context, id uuid.UUID, fn func(tx pgx.Tx, q *dbq.Queries, r ride, b dbq.Booking) error) error {
	return s.repo.Tx(ctx, func(tx pgx.Tx, q *dbq.Queries) error {
		rideID, err := q.GetBookingRideID(ctx, id)
		if db.IsNoRows(err) {
			return httpx.ErrNotFound
		} else if err != nil {
			return err
		}
		r, err := q.LockRideForBooking(ctx, rideID)
		if err != nil {
			return err
		}
		b, err := q.LockBooking(ctx, id)
		if err != nil {
			return err
		}
		return fn(tx, q, r, b)
	})
}

// close moves a live booking to a terminal status and releases its seats. Caller holds the locks.
func (s *Svc) close(ctx context.Context, q *dbq.Queries, b dbq.Booking, to dbq.BookingStatus, by dbq.NullBookingActor, reason *string) error {
	if err := q.CloseBooking(ctx, dbq.CloseBookingParams{ID: b.ID, Status: to, At: s.now(), CancelledBy: by, CancelReason: reason}); err != nil {
		return err
	}
	return q.AdjustRideSeats(ctx, dbq.AdjustRideSeatsParams{ID: b.RideID, Delta: b.Seats})
}

// refundFunding refunds amount of the payment that funded the booking, if one was captured, and
// reports whether it did. A booking made with the fee off has none, so it is never refunded.
func (s *Svc) refundFunding(ctx context.Context, tx pgx.Tx, q *dbq.Queries, bookingID uuid.UUID, amount int32, reason dbq.RefundReason) (bool, error) {
	if amount <= 0 {
		return false, nil
	}
	pa, err := q.GetFundingAttempt(ctx, bookingID)
	if db.IsNoRows(err) {
		return false, nil
	} else if err != nil {
		return false, err
	}
	return min(amount, pa.AmountPaise) > 0, s.refundAttempt(ctx, tx, q, bookingID, pa, amount, reason)
}

func (s *Svc) refundAttempt(ctx context.Context, tx pgx.Tx, q *dbq.Queries, bookingID uuid.UUID, pa dbq.PaymentAttempt, amount int32, reason dbq.RefundReason) error {
	amount = min(amount, pa.AmountPaise)
	if amount <= 0 {
		return nil
	}
	now := s.now()
	rf, err := q.InsertRefund(ctx, dbq.InsertRefundParams{
		ID: uuid.Must(uuid.NewV7()), PaymentAttemptID: pa.ID, BookingID: bookingID, AmountPaise: amount, Reason: reason, NextRetryAt: &now,
	})
	if err != nil {
		return err
	}
	return jobs.Enqueue(ctx, tx, JobSubmitRefund, map[string]uuid.UUID{"refund_id": rf.ID}, now)
}

// push enqueues a send_push job (handler owned by notifications).
func (s *Svc) push(ctx context.Context, tx pgx.Tx, userID uuid.UUID, title, body string, bookingID uuid.UUID) error {
	return jobs.Enqueue(ctx, tx, JobSendPush, map[string]any{
		"user_id": userID, "title": title, "body": body, "data": map[string]string{"booking_id": bookingID.String()},
	}, s.now())
}

func (s *Svc) view(ctx context.Context, caller, id uuid.UUID) (Booking, error) {
	bs, err := s.views(ctx, caller, []uuid.UUID{id})
	if err != nil {
		return Booking{}, err
	}
	if len(bs) == 0 {
		return Booking{}, httpx.ErrNotFound
	}
	return bs[0], nil
}

// views loads bookings in ids order, dropping any the caller is neither passenger nor driver of.
func (s *Svc) views(ctx context.Context, caller uuid.UUID, ids []uuid.UUID) ([]Booking, error) {
	rows, err := s.repo.Q().GetBookingViews(ctx, dbq.GetBookingViewsParams{Ids: ids, CallerID: caller})
	if err != nil {
		return nil, err
	}
	byID := make(map[uuid.UUID]dbq.GetBookingViewsRow, len(rows))
	for _, r := range rows {
		byID[r.ID] = r
	}
	out := []Booking{}
	for _, id := range ids {
		if r, ok := byID[id]; ok && (caller == r.PassengerID || caller == r.DriverID) {
			out = append(out, s.toBooking(r, caller))
		}
	}
	return out, nil
}

func (s *Svc) photoURL(key *string) *string {
	if key == nil {
		return nil
	}
	u := s.photoBase + "/" + *key
	return &u
}

func (s *Svc) toBooking(r dbq.GetBookingViewsRow, caller uuid.UUID) Booking {
	isPassenger := caller == r.PassengerID
	isDriver := caller == r.DriverID
	var plate *string
	if isDriver || (isPassenger && (r.Status == dbq.BookingStatusConfirmed || r.Status == dbq.BookingStatusCompleted)) {
		plate = &r.VehiclePlate
	}
	b := Booking{
		ID: r.ID,
		Ride: RideSummary{
			ID:          r.RideID,
			Driver:      Person{r.DriverID, r.DriverName, s.photoURL(r.DriverPhotoKey), r.DriverRatingAvg, r.DriverRatingCount},
			Vehicle:     Vehicle{r.VehicleMake, r.VehicleModel, r.VehicleColor, plate},
			Origin:      PlacePoint{r.OriginName, r.OriginLat, r.OriginLng},
			Destination: PlacePoint{r.DestName, r.DestLat, r.DestLng},
			DepartAt:    r.DepartAt, ArriveAt: r.DepartAt.Add(time.Duration(r.DurationS) * time.Second),
			SeatsTotal: r.SeatsTotal, SeatsLeft: r.SeatsLeft, PricePaise: r.PricePaise, FeePaise: r.FeePaise,
			Currency: r.RideCurrency, BookingMode: string(r.BookingMode), Status: string(r.RideStatus),
			TripPhase:     rides.TripPhase(r.RideStatus, r.RideHeadingAt),
			BookableUntil: rides.BookableUntil(r.BookingMode, r.DepartAt).UTC(),
			BookingOpen:   r.SeatsLeft > 0 && rides.Bookable(r.RideStatus, r.BookingMode, r.DepartAt, s.now()),
		},
		Passenger:      Person{r.PassengerID, r.PassengerName, s.photoURL(r.PassengerPhotoKey), r.PassengerRatingAvg, r.PassengerRatingCount},
		Seats:          r.Seats,
		SeatPricePaise: r.SeatPricePaise, FeeTotalPaise: r.FeeTotalPaise, Currency: r.Currency,
		Status:        string(r.Status),
		HoldExpiresAt: r.HoldExpiresAt, ApprovalExpiresAt: r.ApprovalExpiresAt,
		CancelReason: r.CancelReason, PaidAt: r.PaidAt, ConfirmedAt: r.ConfirmedAt, ClosedAt: r.ClosedAt, CreatedAt: r.CreatedAt,
		CanRate: r.Status == dbq.BookingStatusCompleted && r.RideCompletedAt != nil &&
			s.now().Before(r.RideCompletedAt.Add(rateWindow)) && !r.CallerRated,
	}
	if isDriver || (isPassenger && (r.Status == dbq.BookingStatusConfirmed || r.Status == dbq.BookingStatusCompleted)) {
		b.Pickup = meetingPoint(r.PickupName, r.PickupAddress, r.PickupLat, r.PickupLng, r.PickupNote)
		b.Drop = meetingPoint(r.DropName, r.DropAddress, r.DropLat, r.DropLng, r.DropNote)
	}
	if r.MyStars != nil {
		b.MyRating = &MyRating{*r.MyStars, r.MyComment}
	}
	if r.CancelledBy.Valid {
		by := string(r.CancelledBy.BookingActor)
		b.CancelledBy = &by
	}
	if isPassenger && r.OrderID != nil {
		var key *string
		if k := s.gw.KeyID(); k != "" {
			key = &k
		}
		b.Payment = &PaymentInfo{*r.OrderID, r.GatewayOrderID, *r.OrderAmountPaise, *r.OrderCurrency, string(r.OrderStatus.PaymentOrderStatus), key, s.gw.DevMode()}
	}
	if isPassenger && r.RefundStatus != "" {
		b.Refund = &RefundInfo{r.RefundAmountPaise, r.RefundStatus, r.RefundReason}
	}
	return b
}

// meetingPoint is nil for rides published before pickup/drop points existed.
func meetingPoint(name, address *string, lat, lng float64, note *string) *rides.MeetingPoint {
	if name == nil {
		return nil
	}
	m := rides.MeetingPoint{Name: *name, Lat: lat, Lng: lng, Note: note}
	if address != nil {
		m.Address = *address
	}
	return &m
}
