package vehicles

import (
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

func (h Handler) list(r *http.Request) (httpx.Response, error) {
	l, err := h.svc.List(r.Context(), authn.User(r).UserID)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(l), nil
}

func (h Handler) create(r *http.Request) (httpx.Response, error) {
	var c Create
	if err := httpx.Decode(r, &c); err != nil {
		return httpx.Response{}, err
	}
	v, err := h.svc.Create(r.Context(), authn.User(r).UserID, c)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.Created(v), nil
}

func (h Handler) patch(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var p Patch
	if err := httpx.Decode(r, &p); err != nil {
		return httpx.Response{}, err
	}
	v, err := h.svc.Patch(r.Context(), authn.User(r).UserID, id, p)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(v), nil
}

func (h Handler) delete(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	if err := h.svc.Delete(r.Context(), authn.User(r).UserID, id); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}
