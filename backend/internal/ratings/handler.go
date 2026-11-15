package ratings

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct{ svc Service }

func (h Handler) submit(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var req SubmitRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	out, err := h.svc.Submit(r.Context(), authn.User(r).UserID, id, req)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.Created(out), nil
}

// handleReveal is the reveal_ratings job handler. Running it twice changes nothing.
func handleReveal(svc Service) func(ctx context.Context, payload json.RawMessage) error {
	return func(ctx context.Context, payload json.RawMessage) error {
		var p revealPayload
		if err := json.Unmarshal(payload, &p); err != nil {
			return fmt.Errorf("reveal_ratings payload: %w", err)
		}
		return svc.RevealDue(ctx, p.BookingID)
	}
}
