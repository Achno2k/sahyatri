// Package notifications delivers push notifications from the send_push job.
// Modules enqueue pushes with Enqueue inside their own transaction.
package notifications

import "github.com/google/uuid"

// KindSendPush is the job kind for one push to every live session of a user.
const KindSendPush = "send_push"

// Push is the send_push job payload.
type Push struct {
	UserID uuid.UUID         `json:"user_id"`
	Title  string            `json:"title"`
	Body   string            `json:"body"`
	Data   map[string]string `json:"data"`
}
