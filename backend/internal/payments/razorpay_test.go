package payments

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestRazorpayFetchRefundSkipsFailed(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"items":[{"id":"rfnd_1","status":"failed","receipt":"r1"},{"id":"rfnd_2","status":"processed","receipt":"r2"}]}`))
	}))
	defer srv.Close()
	rz := NewRazorpay("k", "s")
	rz.base = srv.URL
	if _, err := rz.FetchRefund(context.Background(), "pay_1", "r1"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("failed refund must not be reused: %v", err)
	}
	if rf, err := rz.FetchRefund(context.Background(), "pay_1", "r2"); err != nil || rf.ID != "rfnd_2" {
		t.Fatalf("processed refund: %v %+v", err, rf)
	}
}
