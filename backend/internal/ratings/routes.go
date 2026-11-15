package ratings

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

// Mount registers the rating route on authed and the reveal_ratings job handler on worker.
func Mount(authed chi.Router, worker *jobs.Worker, svc Service) {
	h := Handler{svc}
	authed.Post("/bookings/{id}/rating", httpx.Handle(h.submit))
	worker.Register(KindRevealRatings, handleReveal(svc))
}
