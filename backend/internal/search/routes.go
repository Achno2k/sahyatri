// Package search finds scheduled rides near both ends of a trip on an India-time day.
package search

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers GET /search/rides on an authed router.
func Mount(r chi.Router, s Service) {
	r.Get("/search/rides", httpx.Handle(handler{s}.rides))
}
