package rides

import (
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type handler struct{ s Service }

func (h handler) create(r *http.Request) (httpx.Response, error) {
	var in CreateRequest
	if err := httpx.Decode(r, &in); err != nil {
		return httpx.Response{}, err
	}
	ride, err := h.s.Create(r.Context(), authn.User(r).UserID, in)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.Created(ride), nil
}

func (h handler) get(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	ride, err := h.s.Get(r.Context(), authn.User(r).UserID, id)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(ride), nil
}

func (h handler) update(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var in PatchRequest
	if err := httpx.Decode(r, &in); err != nil {
		return httpx.Response{}, err
	}
	ride, err := h.s.Update(r.Context(), authn.User(r).UserID, id, in)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(ride), nil
}

func (h handler) listMine(r *http.Request) (httpx.Response, error) {
	items, err := h.s.ListMine(r.Context(), authn.User(r).UserID, r.URL.Query().Get("tab"))
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(listResponse{Items: items}), nil
}
