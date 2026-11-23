// Package appconfig serves the server switches the app reads at start (GET /v1/config, no auth).
package appconfig

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Config is the AppConfig schema.
type Config struct {
	BookingFeeEnabled bool `json:"booking_fee_enabled"`
}

// Mount registers GET /config on the public /v1 router.
func Mount(r chi.Router, c Config) {
	r.Get("/config", httpx.Handle(func(*http.Request) (httpx.Response, error) { return httpx.OK(c), nil }))
}
