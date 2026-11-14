package chat

import (
	"context"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/coder/websocket"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Handler struct {
	svc    Service
	hub    *Hub
	tokens *authn.Tokens
}

func (h Handler) open(r *http.Request) (httpx.Response, error) {
	rideID, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	c, err := h.svc.Open(r.Context(), rideID, authn.User(r).UserID)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(c), nil
}

func (h Handler) openForBooking(r *http.Request) (httpx.Response, error) {
	bookingID, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	c, err := h.svc.OpenForBooking(r.Context(), authn.User(r).UserID, bookingID)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(c), nil
}

func (h Handler) list(r *http.Request) (httpx.Response, error) {
	l, err := h.svc.List(r.Context(), authn.User(r).UserID)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(l), nil
}

func (h Handler) messages(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	limit, err := httpx.QueryLimit(r, 50, 100)
	if err != nil {
		return httpx.Response{}, err
	}
	var after int64
	if s := r.URL.Query().Get("after_seq"); s != "" {
		if after, err = strconv.ParseInt(s, 10, 64); err != nil || after < 0 {
			return httpx.Response{}, httpx.Invalid("after_seq", "must be a whole number, 0 or more")
		}
	}
	l, err := h.svc.Messages(r.Context(), authn.User(r).UserID, id, after, limit)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(l), nil
}

func (h Handler) send(r *http.Request) (httpx.Response, error) {
	id, err := httpx.PathUUID(r, "id")
	if err != nil {
		return httpx.Response{}, err
	}
	var req SendRequest
	if err := httpx.Decode(r, &req); err != nil {
		return httpx.Response{}, err
	}
	m, created, err := h.svc.Send(r.Context(), authn.User(r).UserID, id, req)
	if err != nil {
		return httpx.Response{}, err
	}
	if created {
		return httpx.Created(m), nil
	}
	return httpx.OK(m), nil
}

// ws upgrades to a WebSocket that receives the user's chat messages until the access token expires.
func (h Handler) ws(w http.ResponseWriter, r *http.Request) {
	raw := r.URL.Query().Get("access_token")
	if raw == "" {
		raw, _ = strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	}
	claims, err := h.tokens.Parse(raw)
	if err != nil {
		httpx.WriteError(w, r, httpx.ErrUnauthorized)
		return
	}
	conn, err := websocket.Accept(w, r, nil)
	if err != nil {
		return // Accept already wrote the error response
	}
	defer conn.CloseNow()

	ctx, cancel := context.WithDeadline(r.Context(), claims.ExpiresAt)
	defer cancel()
	ctx = conn.CloseRead(ctx) // the client sends nothing; this notices when it disconnects
	c := &client{send: make(chan []byte, 32), cancel: cancel}
	h.hub.add(claims.UserID, c)
	defer h.hub.remove(claims.UserID, c)

	for {
		select {
		case <-ctx.Done():
			conn.Close(websocket.StatusNormalClosure, "reconnect")
			return
		case b := <-c.send:
			wctx, wcancel := context.WithTimeout(ctx, 10*time.Second)
			err := conn.Write(wctx, websocket.MessageText, b)
			wcancel()
			if err != nil {
				return
			}
		}
	}
}
