package users

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the users routes on a router that already requires authentication.
func Mount(authed chi.Router, svc Service) {
	h := Handler{svc}
	authed.Get("/me", httpx.Handle(h.me))
	authed.Patch("/me", httpx.Handle(h.patchMe))
	authed.Post("/me/photo-url", httpx.Handle(h.photoURL))
	authed.Put("/me/fcm-token", httpx.Handle(h.fcmToken))
	authed.Get("/users/{id}", httpx.Handle(h.public))
	authed.Get("/users/{id}/ratings", httpx.Handle(h.ratings))
}
