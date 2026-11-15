// Package rides publishes, shows, edits and lists a driver's rides.
// Cancel and the bookings routes under /rides/{id} belong to the bookings module.
package rides

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the ride routes on an authed router. Publishing needs onboarding.
func Mount(r chi.Router, s Service, onboarded authn.OnboardedFunc) {
	h := handler{s}
	r.With(authn.RequireOnboarded(onboarded)).Post("/rides", httpx.Handle(h.create))
	r.Get("/rides/{id}", httpx.Handle(h.get))
	r.Patch("/rides/{id}", httpx.Handle(h.update))
	r.Get("/me/rides", httpx.Handle(h.listMine))
}
