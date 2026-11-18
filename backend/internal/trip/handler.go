package trip

import (
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type handler struct{ s Service }

func (h handler) heading(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	ride, err := h.s.Heading(r.Context(), authn.User(r).UserID, id)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(ride), nil
}

func (h handler) rideLocation(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var req LocationRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	pts := make([]Point, len(req.Points))
	for i := range req.Points {
		pts[i] = req.Points[i].point()
	}
	n, err := h.s.RideLocation(r.Context(), authn.User(r).UserID, id, pts)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(map[string]int{"accepted": n}), nil
}

func (h handler) live(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	snap, err := h.s.Live(r.Context(), authn.User(r).UserID, id)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(snap), nil
}

func (h handler) bookingLocation(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var req PointIn
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	if err := h.s.BookingLocation(r.Context(), authn.User(r).UserID, id, req.point()); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

func (h handler) signal(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var req SignalRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	m, created, err := h.s.Signal(r.Context(), authn.User(r).UserID, id, req)
	if err != nil {
		return httpx.Response{}, err
	}
	if created {
		return httpx.Created(m), nil
	}
	return httpx.OK(m), nil
}
