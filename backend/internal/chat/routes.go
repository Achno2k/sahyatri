package chat

import (
	"net/http"

	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers /ws on public (it authenticates itself) and the REST routes on authed.
// Opening a conversation and sending need onboarding.
func Mount(public, authed chi.Router, svc Service, hub *Hub, tokens *authn.Tokens, onboarded authn.OnboardedFunc) {
	h := Handler{svc: svc, hub: hub, tokens: tokens}
	needOnboarding := authn.RequireOnboarded(onboarded)
	public.Get("/ws", http.HandlerFunc(h.ws))
	authed.With(needOnboarding).Post("/rides/{id}/conversation", httpx.Handle(h.open))
	authed.With(needOnboarding).Post("/bookings/{id}/conversation", httpx.Handle(h.openForBooking))
	authed.Get("/conversations", httpx.Handle(h.list))
	authed.Get("/conversations/{id}/messages", httpx.Handle(h.messages))
	authed.With(needOnboarding).Post("/conversations/{id}/messages", httpx.Handle(h.send))
}
