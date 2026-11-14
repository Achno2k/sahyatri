package auth

import (
	"net/http"
	"net/netip"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

// clientIP is the TCP peer (see the RealIP note in main.go). nil when it cannot be parsed.
func clientIP(r *http.Request) *netip.Addr {
	ap, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil {
		return nil
	}
	a := ap.Addr().Unmap()
	return &a
}

func (h Handler) otpSend(r *http.Request) (httpx.Response, error) {
	var req OtpSendRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	out, err := h.svc.SendOtp(r.Context(), req.Phone, clientIP(r))
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(out), nil
}

func (h Handler) otpVerify(r *http.Request) (httpx.Response, error) {
	var req OtpVerifyRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	out, err := h.svc.VerifyOtp(r.Context(), req)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(out), nil
}

func (h Handler) social(provider dbq.AuthProvider) httpx.HandlerFunc {
	return func(r *http.Request) (httpx.Response, error) {
		var req SocialRequest
		if err := httpx.Decode(r, &req); err != nil {
			return httpx.Response{}, err
		}
		out, err := h.svc.Social(r.Context(), provider, req)
		if err != nil {
			return httpx.Response{}, err
		}
		return httpx.OK(out), nil
	}
}

func (h Handler) refresh(r *http.Request) (httpx.Response, error) {
	var req RefreshRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	out, err := h.svc.Refresh(r.Context(), req.RefreshToken)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(out), nil
}

func (h Handler) logout(r *http.Request) (httpx.Response, error) {
	c := authn.User(r)
	if err := h.svc.Logout(r.Context(), c.UserID, c.SessionID); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

func (h Handler) logoutAll(r *http.Request) (httpx.Response, error) {
	if err := h.svc.LogoutAll(r.Context(), authn.User(r).UserID); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

func (h Handler) phoneSend(r *http.Request) (httpx.Response, error) {
	var req OtpSendRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	out, err := h.svc.SendLinkOtp(r.Context(), authn.User(r).UserID, req.Phone, clientIP(r))
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(out), nil
}

func (h Handler) phoneVerify(r *http.Request) (httpx.Response, error) {
	var req PhoneVerifyRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	me, err := h.svc.VerifyLinkOtp(r.Context(), authn.User(r).UserID, req)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(me), nil
}
