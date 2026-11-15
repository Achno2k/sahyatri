package payments

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the public (unauthenticated) payment routes.
func Mount(r chi.Router, h *Handler) {
	r.Post("/webhooks/razorpay", httpx.Handle(h.Webhook))
}
