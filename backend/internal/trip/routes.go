package trip

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

// Mount registers the trip routes on an authed router.
func Mount(r chi.Router, s Service) {
	h := handler{s}
	r.Post("/rides/{id}/heading", httpx.Handle(h.heading))
	r.Post("/rides/{id}/location", httpx.Handle(h.rideLocation))
	r.Get("/rides/{id}/live", httpx.Handle(h.live))
	r.Post("/bookings/{id}/location", httpx.Handle(h.bookingLocation))
	r.Post("/bookings/{id}/signal", httpx.Handle(h.signal))
}

// Register adds the purge_trails job handler.
func Register(worker *jobs.Worker, s Service) {
	worker.Register(JobPurgeTrails, s.PurgeTrails)
}
