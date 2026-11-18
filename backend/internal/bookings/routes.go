package bookings

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the booking routes on an authed router. onboarded gates requesting seats.
// devEndpoints adds POST /dev/rides/{id}/complete (DEV_ENDPOINTS=true); otherwise it is a 404.
func Mount(r chi.Router, h *Handler, onboarded func(http.Handler) http.Handler, devEndpoints bool) {
	r.With(onboarded).Post("/rides/{id}/bookings", httpx.Handle(h.Request))
	r.Get("/rides/{id}/bookings", httpx.Handle(h.ListRide))
	r.Post("/rides/{id}/cancel", httpx.Handle(h.CancelRide))
	r.Post("/rides/{id}/start", httpx.Handle(h.StartRide))
	r.Post("/rides/{id}/end", httpx.Handle(h.EndRide))
	r.Get("/bookings/{id}", httpx.Handle(h.Get))
	r.Get("/me/bookings", httpx.Handle(h.ListMine))
	r.Post("/bookings/{id}/accept", httpx.Handle(h.Accept))
	r.Post("/bookings/{id}/decline", httpx.Handle(h.Decline))
	r.Post("/bookings/{id}/cancel", httpx.Handle(h.Cancel))
	r.Post("/bookings/{id}/payment/verify", httpx.Handle(h.Verify))
	if devEndpoints {
		r.Post("/dev/rides/{id}/complete", httpx.Handle(h.DevComplete))
	}
}
