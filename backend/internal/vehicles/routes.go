package vehicles

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the vehicles routes on a router that already requires authentication.
func Mount(authed chi.Router, svc Service) {
	h := Handler{svc}
	authed.Get("/vehicles", httpx.Handle(h.list))
	authed.Post("/vehicles", httpx.Handle(h.create))
	authed.Patch("/vehicles/{id}", httpx.Handle(h.patch))
	authed.Delete("/vehicles/{id}", httpx.Handle(h.delete))
}
