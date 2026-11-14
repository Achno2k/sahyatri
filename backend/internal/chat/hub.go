package chat

import (
	"context"
	"encoding/json"
	"sync"

	"github.com/google/uuid"
)

// Hub is the in-process registry of open sockets (one API instance, per the LLD).
type Hub struct {
	mu    sync.Mutex
	conns map[uuid.UUID]map[*client]struct{}
}

type client struct {
	send   chan []byte
	cancel context.CancelFunc // closes the socket; the client reconnects and refetches with after_seq
}

func NewHub() *Hub { return &Hub{conns: map[uuid.UUID]map[*client]struct{}{}} }

func (h *Hub) add(user uuid.UUID, c *client) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.conns[user] == nil {
		h.conns[user] = map[*client]struct{}{}
	}
	h.conns[user][c] = struct{}{}
}

func (h *Hub) remove(user uuid.UUID, c *client) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.conns[user], c)
	if len(h.conns[user]) == 0 {
		delete(h.conns, user)
	}
}

// Publish queues v for every socket of each user. A socket whose queue is full is closed instead of blocking.
func (h *Hub) Publish(v any, userIDs ...uuid.UUID) {
	b, err := json.Marshal(v)
	if err != nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, u := range userIDs {
		for c := range h.conns[u] {
			select {
			case c.send <- b:
			default:
				c.cancel()
			}
		}
	}
}
