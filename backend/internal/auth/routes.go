package auth

import (
	"github.com/go-chi/chi/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Mount registers the sign-in routes on public and the session routes on authed.
func Mount(public, authed chi.Router, svc Service) {
	h := Handler{svc}
	public.Post("/auth/otp/send", httpx.Handle(h.otpSend))
	public.Post("/auth/otp/verify", httpx.Handle(h.otpVerify))
	public.Post("/auth/google", httpx.Handle(h.social(dbq.AuthProviderGoogle)))
	public.Post("/auth/apple", httpx.Handle(h.social(dbq.AuthProviderApple)))
	public.Post("/auth/refresh", httpx.Handle(h.refresh))
	authed.Post("/auth/logout", httpx.Handle(h.logout))
	authed.Post("/auth/logout-all", httpx.Handle(h.logoutAll))
	authed.Post("/me/phone/send", httpx.Handle(h.phoneSend))
	authed.Post("/me/phone/verify", httpx.Handle(h.phoneVerify))
}
