// Package places proxies place autocomplete and routing so the maps key stays off the device.
package places

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the places routes on an authed router.
func Mount(r chi.Router, s Service) {
	h := handler{s}
	r.Get("/places/autocomplete", httpx.Handle(h.autocomplete))
	r.Get("/places/route", httpx.Handle(h.route))
	r.Post("/places/route", httpx.Handle(h.routeOptions))
	r.Get("/places/nearby", httpx.Handle(h.nearby))
}
