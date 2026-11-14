package payments

import (
	"context"
	"errors"
	"strings"

	"github.com/google/uuid"
)

// Payment is a gateway payment as fetched from the gateway (never from the client).
type Payment struct {
	ID          string
	OrderID     string
	AmountPaise int
	Currency    string
	Status      string // "captured" is the only status that funds a booking
}

// Refund is a gateway refund.
type Refund struct {
	ID     string
	Status string // "processed" = succeeded, "failed", anything else = pending
}

// ErrNotFound is returned by gateway lookups that find nothing.
var ErrNotFound = errors.New("payments: not found at gateway")

// Gateway is the payment provider (Razorpay, or the dev fake).
type Gateway interface {
	// CreateOrder returns the gateway order ID. receipt is our payment_orders.id; an order
	// already created with that receipt is returned instead of a second one.
	CreateOrder(ctx context.Context, receipt string, amountPaise int, currency string) (string, error)
	VerifySignature(gatewayOrderID, gatewayPaymentID, signature string) bool
	// FetchPayment looks a payment up at the gateway. orderID is the order we expect it to pay
	// (used only by the dev fake, which has no state).
	FetchPayment(ctx context.Context, paymentID, orderID string) (Payment, error)
	// FetchOrderPayments lists the payments made against an order (for reconciliation).
	FetchOrderPayments(ctx context.Context, orderID string) ([]Payment, error)
	// CreateRefund refunds part or all of a payment. receipt is our refunds.id.
	CreateRefund(ctx context.Context, paymentID string, amountPaise int, receipt string) (Refund, error)
	// FetchRefund finds the refund created with receipt on a payment, or ErrNotFound.
	FetchRefund(ctx context.Context, paymentID, receipt string) (Refund, error)
	// KeyID is the public key for the checkout sheet; "" in dev mode.
	KeyID() string
	DevMode() bool
}

// Dev is the fake gateway for PAYMENTS_DEV_MODE: orders "dev_order_<uuid>", signature "dev",
// payment IDs "dev_pay_*" are captured for the order amount, refunds always succeed.
type Dev struct {
	// OrderAmount returns the amount of the order with this gateway ID.
	OrderAmount func(ctx context.Context, gatewayOrderID string) (int, error)
}

func (Dev) CreateOrder(context.Context, string, int, string) (string, error) {
	return "dev_order_" + uuid.NewString(), nil
}

func (Dev) VerifySignature(orderID, paymentID, signature string) bool {
	return signature == "dev" && strings.HasPrefix(orderID, "dev_order_") && strings.HasPrefix(paymentID, "dev_pay_")
}

func (d Dev) FetchPayment(ctx context.Context, paymentID, orderID string) (Payment, error) {
	if !strings.HasPrefix(paymentID, "dev_pay_") {
		return Payment{}, ErrNotFound
	}
	amount, err := d.OrderAmount(ctx, orderID)
	if err != nil {
		return Payment{}, err
	}
	return Payment{ID: paymentID, OrderID: orderID, AmountPaise: amount, Currency: "INR", Status: "captured"}, nil
}

// FetchOrderPayments returns nothing: dev payments exist only through verify.
func (Dev) FetchOrderPayments(context.Context, string) ([]Payment, error) { return nil, nil }

func (Dev) CreateRefund(_ context.Context, _ string, _ int, receipt string) (Refund, error) {
	return Refund{ID: "dev_rfnd_" + receipt, Status: "processed"}, nil
}

func (Dev) FetchRefund(_ context.Context, _ string, receipt string) (Refund, error) {
	return Refund{ID: "dev_rfnd_" + receipt, Status: "processed"}, nil
}

func (Dev) KeyID() string { return "" }
func (Dev) DevMode() bool { return true }
