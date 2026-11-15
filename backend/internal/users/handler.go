package users

import (
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

func (h Handler) me(r *http.Request) (httpx.Response, error) {
	me, err := h.svc.Me(r.Context(), authn.User(r).UserID)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(me), nil
}

func (h Handler) patchMe(r *http.Request) (httpx.Response, error) {
	var p MePatch
	if err := httpx.Decode(r, &p); err != nil {
		return httpx.Response{}, err
	}
	me, err := h.svc.PatchMe(r.Context(), authn.User(r).UserID, p)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(me), nil
}

func (h Handler) photoURL(r *http.Request) (httpx.Response, error) {
	var req PhotoURLRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	up, err := h.svc.PhotoURL(r.Context(), authn.User(r).UserID, req)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(up), nil
}

func (h Handler) fcmToken(r *http.Request) (httpx.Response, error) {
	var req FcmTokenRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	c := authn.User(r)
	if err := h.svc.SetFcmToken(r.Context(), c.UserID, c.SessionID, req.FcmToken); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

func (h Handler) public(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	u, err := h.svc.Public(r.Context(), id)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(u), nil
}

func (h Handler) ratings(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	limit, err := httpx.QueryLimit(r, 20, 50)
	if err != nil {
		return httpx.Response{}, err
	}
	page, err := h.svc.Ratings(r.Context(), id, r.URL.Query().Get("cursor"), limit)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(page), nil
}
