package payments

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

const (
	JobSubmitRefund      = "submit_refund"
	JobReconcilePayments = "reconcile_payments"
	reconcileEvery       = 15 * time.Minute
)

// Capturer applies a captured payment to its booking (bookings.Svc.Capture). Repeats are no-ops.
type Capturer interface {
	Capture(ctx context.Context, bookingID uuid.UUID, p Payment) error
}

// Service handles the webhook, refund submission and reconciliation.
type Service interface {
	Webhook(ctx context.Context, body []byte, signature, eventID string) error
}

type Svc struct {
	repo          Repo
	gw            Gateway
	capt          Capturer
	webhookSecret string
	log           *slog.Logger
	Now           func() time.Time
}

func NewService(repo Repo, gw Gateway, capt Capturer, webhookSecret string, log *slog.Logger) *Svc {
	return &Svc{repo: repo, gw: gw, capt: capt, webhookSecret: webhookSecret, log: log, Now: time.Now}
}

var errBadSignature = httpx.E(400, "bad_signature", "Bad signature.")

// Webhook verifies the signature over the raw body, stores the event, then processes it.
// An error makes Razorpay redeliver; a stored but unprocessed event is processed again then.
func (s *Svc) Webhook(ctx context.Context, body []byte, signature, eventID string) error {
	if s.webhookSecret == "" || !validHMAC(body, signature, s.webhookSecret) {
		return errBadSignature
	}
	var ev webhookEvent
	if err := json.Unmarshal(body, &ev); err != nil {
		return httpx.E(400, "invalid_json", "Body is not valid JSON.")
	}
	if eventID == "" {
		h := sha256.Sum256(body)
		eventID = "sha256:" + hex.EncodeToString(h[:])
	}
	q := s.repo.Q()
	row, err := q.UpsertWebhookEvent(ctx, dbq.UpsertWebhookEventParams{
		ID: uuid.Must(uuid.NewV7()), Provider: "razorpay", EventID: eventID, Type: ev.Event, Payload: body,
	})
	if err != nil {
		return err
	}
	if row.ProcessedAt != nil {
		return nil
	}
	if err := s.process(ctx, ev); err != nil {
		return err
	}
	return q.SetWebhookEventProcessed(ctx, row.ID)
}

func (s *Svc) process(ctx context.Context, ev webhookEvent) error {
	switch {
	case ev.Event == "payment.captured" && ev.Payload.Payment != nil:
		e := ev.Payload.Payment.Entity
		return s.captureForOrder(ctx, Payment{ID: e.ID, OrderID: e.OrderID, AmountPaise: e.Amount, Currency: e.Currency, Status: e.Status})
	case ev.Event == "refund.processed" && ev.Payload.Refund != nil:
		id := ev.Payload.Refund.Entity.ID
		return s.repo.Q().SetRefundSucceededByGatewayID(ctx, &id)
	}
	return nil // other events: stored only; reconcile covers failures
}

// captureForOrder finds our order for a gateway payment and captures it. Unknown orders and
// mismatching payments are logged and dropped (they are not ours to apply).
func (s *Svc) captureForOrder(ctx context.Context, p Payment) error {
	o, err := s.repo.Q().GetOrderByGatewayID(ctx, &p.OrderID)
	if db.IsNoRows(err) {
		s.log.Warn("payments: capture for unknown order", slog.String("order_id", p.OrderID), slog.String("payment_id", p.ID))
		return nil
	} else if err != nil {
		return err
	}
	err = s.capt.Capture(ctx, o.BookingID, p)
	var apiErr *httpx.Error
	if errors.As(err, &apiErr) {
		s.log.Warn("payments: capture refused", slog.String("payment_id", p.ID), slog.String("code", apiErr.Code))
		return nil
	}
	return err
}

func validHMAC(body []byte, signature, secret string) bool {
	m := hmac.New(sha256.New, []byte(secret))
	m.Write(body)
	return hmac.Equal([]byte(hex.EncodeToString(m.Sum(nil))), []byte(signature))
}

// SubmitRefund is the submit_refund job. It first asks the gateway whether a refund with our
// receipt already exists (a lost response), and only creates one when none does.
func (s *Svc) SubmitRefund(ctx context.Context, payload json.RawMessage) error {
	var p refundPayload
	if err := json.Unmarshal(payload, &p); err != nil {
		return err
	}
	id, err := uuid.Parse(p.RefundID)
	if err != nil {
		return err
	}
	return s.submitRefund(ctx, id)
}

func (s *Svc) submitRefund(ctx context.Context, id uuid.UUID) error {
	return s.repo.Tx(ctx, func(q *dbq.Queries) error {
		rf, err := q.LockRefund(ctx, id)
		if err != nil {
			return err
		}
		if rf.Status == dbq.RefundStatusSucceeded {
			return nil
		}
		receipt := rf.ID.String()
		res, err := s.gw.FetchRefund(ctx, rf.GatewayPaymentID, receipt)
		if errors.Is(err, ErrNotFound) {
			res, err = s.gw.CreateRefund(ctx, rf.GatewayPaymentID, int(rf.AmountPaise), receipt)
		}
		if err != nil {
			msg := err.Error()
			next := s.Now().Add(jobs.Backoff(int(rf.RetryCount) + 1))
			return q.SetRefundFailed(ctx, dbq.SetRefundFailedParams{ID: rf.ID, NextRetryAt: &next, LastError: &msg})
		}
		switch res.Status {
		case "processed":
			return q.SetRefundSucceeded(ctx, dbq.SetRefundSucceededParams{ID: rf.ID, GatewayRefundID: &res.ID})
		case "failed":
			msg := "gateway reported refund failed"
			next := s.Now().Add(jobs.Backoff(int(rf.RetryCount) + 1))
			return q.SetRefundFailed(ctx, dbq.SetRefundFailedParams{ID: rf.ID, NextRetryAt: &next, LastError: &msg})
		default:
			return q.SetRefundSubmitted(ctx, dbq.SetRefundSubmittedParams{ID: rf.ID, GatewayRefundID: &res.ID})
		}
	})
}

// Reconcile is the reconcile_payments job (every 15 min): resubmits due or stuck refunds and
// looks up gateway payments on unpaid orders and on orders of terminal bookings (captures we
// never heard about; Capture applies or refunds each one, and skips ones already recorded).
func (s *Svc) Reconcile(ctx context.Context, _ json.RawMessage) error {
	q := s.repo.Q()
	var errs []error
	ids, err := q.ListRefundsToSubmit(ctx)
	errs = append(errs, err)
	for _, id := range ids {
		errs = append(errs, s.submitRefund(ctx, id))
	}
	for after := uuid.Nil; ; {
		orders, err := q.ListOrdersToReconcile(ctx, after)
		if err != nil {
			errs = append(errs, err)
			break
		}
		for _, o := range orders {
			ps, err := s.gw.FetchOrderPayments(ctx, *o.GatewayOrderID)
			errs = append(errs, err)
			for _, p := range ps {
				if p.Status == "captured" {
					errs = append(errs, s.captureForOrder(ctx, p))
				}
			}
			after = o.ID
		}
		if len(orders) < 100 {
			break
		}
	}
	if err := errors.Join(errs...); err != nil {
		s.log.Warn("payments: reconcile", slog.String("err", err.Error()))
	}
	return jobs.Enqueue(ctx, s.repo.DB(), JobReconcilePayments, struct{}{}, s.Now().Add(reconcileEvery))
}

// StartReconcile makes sure one pending reconcile_payments job exists. Call once at startup.
func StartReconcile(ctx context.Context, repo Repo) error {
	if err := repo.Q().EnsureReconcileJob(ctx, uuid.Must(uuid.NewV7())); err != nil {
		return fmt.Errorf("payments: seed reconcile job: %w", err)
	}
	return nil
}
