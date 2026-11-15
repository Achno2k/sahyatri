package payments

import (
	"io"
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

func NewHandler(svc Service) *Handler { return &Handler{svc} }

// Webhook is POST /webhooks/razorpay (no auth; HMAC over the raw body).
func (h *Handler) Webhook(r *http.Request) (httpx.Response, error) {
	body, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
	if err != nil {
		return httpx.Response{}, httpx.E(http.StatusBadRequest, "invalid_json", "Could not read body.")
	}
	if err := h.svc.Webhook(r.Context(), body, r.Header.Get("X-Razorpay-Signature"), r.Header.Get("X-Razorpay-Event-Id")); err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(map[string]string{"status": "ok"}), nil
}
