package payments

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"time"
)

// Razorpay is the live gateway (REST API v1, basic auth with key ID and secret).
type Razorpay struct {
	keyID, secret string
	base          string
	http          *http.Client
}

func NewRazorpay(keyID, secret string) *Razorpay {
	return &Razorpay{keyID: keyID, secret: secret, base: "https://api.razorpay.com/v1", http: &http.Client{Timeout: 15 * time.Second}}
}

func (r *Razorpay) KeyID() string { return r.keyID }
func (r *Razorpay) DevMode() bool { return false }

type rzPayment struct {
	ID       string `json:"id"`
	OrderID  string `json:"order_id"`
	Amount   int    `json:"amount"`
	Currency string `json:"currency"`
	Status   string `json:"status"`
}

func (p rzPayment) toPayment() Payment {
	return Payment{ID: p.ID, OrderID: p.OrderID, AmountPaise: p.Amount, Currency: p.Currency, Status: p.Status}
}

type rzRefund struct {
	ID      string `json:"id"`
	Status  string `json:"status"`
	Receipt string `json:"receipt"`
}

func (r *Razorpay) CreateOrder(ctx context.Context, receipt string, amountPaise int, currency string) (string, error) {
	var found struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	if err := r.do(ctx, http.MethodGet, "/orders?receipt="+url.QueryEscape(receipt), nil, &found); err != nil {
		return "", err
	}
	if len(found.Items) > 0 {
		return found.Items[0].ID, nil
	}
	var o struct {
		ID string `json:"id"`
	}
	err := r.do(ctx, http.MethodPost, "/orders", map[string]any{"amount": amountPaise, "currency": currency, "receipt": receipt}, &o)
	return o.ID, err
}

// VerifySignature checks the checkout signature: HMAC-SHA256(order_id|payment_id, key secret).
func (r *Razorpay) VerifySignature(orderID, paymentID, signature string) bool {
	m := hmac.New(sha256.New, []byte(r.secret))
	m.Write([]byte(orderID + "|" + paymentID))
	return hmac.Equal([]byte(hex.EncodeToString(m.Sum(nil))), []byte(signature))
}

func (r *Razorpay) FetchPayment(ctx context.Context, paymentID, _ string) (Payment, error) {
	var p rzPayment
	err := r.do(ctx, http.MethodGet, "/payments/"+url.PathEscape(paymentID), nil, &p)
	return p.toPayment(), err
}

func (r *Razorpay) FetchOrderPayments(ctx context.Context, orderID string) ([]Payment, error) {
	var res struct {
		Items []rzPayment `json:"items"`
	}
	if err := r.do(ctx, http.MethodGet, "/orders/"+url.PathEscape(orderID)+"/payments", nil, &res); err != nil {
		return nil, err
	}
	out := make([]Payment, len(res.Items))
	for i, p := range res.Items {
		out[i] = p.toPayment()
	}
	return out, nil
}

func (r *Razorpay) CreateRefund(ctx context.Context, paymentID string, amountPaise int, receipt string) (Refund, error) {
	var rf rzRefund
	err := r.do(ctx, http.MethodPost, "/payments/"+url.PathEscape(paymentID)+"/refund", map[string]any{"amount": amountPaise, "receipt": receipt}, &rf)
	return Refund{ID: rf.ID, Status: rf.Status}, err
}

func (r *Razorpay) FetchRefund(ctx context.Context, paymentID, receipt string) (Refund, error) {
	var res struct {
		Items []rzRefund `json:"items"`
	}
	if err := r.do(ctx, http.MethodGet, "/payments/"+url.PathEscape(paymentID)+"/refunds?count=100", nil, &res); err != nil {
		return Refund{}, err
	}
	for _, rf := range res.Items {
		if rf.Receipt == receipt && rf.Status != "failed" { // a failed refund is retried as a new one
			return Refund{ID: rf.ID, Status: rf.Status}, nil
		}
	}
	return Refund{}, ErrNotFound
}

// do sends a request. 400 and 404 (Razorpay's answer for unknown IDs) become ErrNotFound.
func (r *Razorpay) do(ctx context.Context, method, path string, body, out any) error {
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, r.base+path, rd)
	if err != nil {
		return err
	}
	req.SetBasicAuth(r.keyID, r.secret)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	res, err := r.http.Do(req)
	if err != nil {
		return fmt.Errorf("razorpay %s %s: %w", method, path, err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	switch {
	case res.StatusCode == http.StatusNotFound || res.StatusCode == http.StatusBadRequest:
		return fmt.Errorf("razorpay %s %s: %d %s: %w", method, path, res.StatusCode, b, ErrNotFound)
	case res.StatusCode >= 300:
		return fmt.Errorf("razorpay %s %s: %d %s", method, path, res.StatusCode, b)
	}
	return json.Unmarshal(b, out)
}
