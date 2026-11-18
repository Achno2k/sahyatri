package bookings

import (
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

func NewHandler(svc Service) *Handler { return &Handler{svc} }

func (h *Handler) Request(r *http.Request) (httpx.Response, error) {
	rideID, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	key := r.Header.Get("Idempotency-Key")
	if len(key) < 8 || len(key) > 100 {
		return httpx.Response{}, httpx.Invalid("Idempotency-Key", "header required, 8 to 100 characters")
	}
	var body RequestBody
	if err := httpx.Decode(r, &body); err != nil {
		return httpx.Response{}, err
	}
	b, created, err := h.svc.Request(r.Context(), authn.User(r).UserID, rideID, key, body.Seats)
	if err != nil {
		return httpx.Response{}, err
	}
	if created {
		return httpx.Created(b), nil
	}
	return httpx.OK(b), nil
}

func (h *Handler) Get(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.Get(r.Context(), authn.User(r).UserID, id))
}

func (h *Handler) ListMine(r *http.Request) (httpx.Response, error) {
	bs, err := h.svc.ListMine(r.Context(), authn.User(r).UserID, r.URL.Query().Get("tab"))
	return ok(List{bs}, err)
}

func (h *Handler) ListRide(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	bs, err := h.svc.ListRide(r.Context(), authn.User(r).UserID, id)
	return ok(List{bs}, err)
}

func (h *Handler) Verify(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var body VerifyBody
	if err := httpx.Decode(r, &body); err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.VerifyPayment(r.Context(), authn.User(r).UserID, id, body))
}

func (h *Handler) Accept(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.Accept(r.Context(), authn.User(r).UserID, id))
}

func (h *Handler) Decline(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.Decline(r.Context(), authn.User(r).UserID, id))
}

func (h *Handler) Cancel(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	body, err := optionalReason(r)
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.Cancel(r.Context(), authn.User(r).UserID, id, body.Reason))
}

func (h *Handler) CancelRide(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	body, err := optionalReason(r)
	if err != nil {
		return httpx.Response{}, err
	}
	if err := h.svc.CancelRide(r.Context(), authn.User(r).UserID, id, body.Reason); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

func (h *Handler) StartRide(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.StartRide(r.Context(), authn.User(r).UserID, id))
}

func (h *Handler) EndRide(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	return ok(h.svc.EndRide(r.Context(), authn.User(r).UserID, id))
}

func (h *Handler) DevComplete(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	if err := h.svc.DevCompleteRide(r.Context(), authn.User(r).UserID, id); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), nil
}

// optionalReason decodes {"reason"} when a body was sent; the body is optional.
func optionalReason(r *http.Request) (ReasonBody, error) {
	var body ReasonBody
	if r.ContentLength == 0 {
		return body, nil
	}
	return body, httpx.Decode(r, &body)
}

func ok(v any, err error) (httpx.Response, error) {
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(v), nil
}
