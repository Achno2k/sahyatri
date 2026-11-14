// Package chat is passenger-driver messaging per ride: REST send and history, live delivery over /ws.
package chat

import (
	"net/http"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

const (
	maxNewConversationsPerDay = 10
	maxMessagesPerMinute      = 20
)

var (
	errOwnRide      = httpx.E(http.StatusConflict, "own_ride", "You cannot chat about your own ride.")
	errInvalidState = httpx.E(http.StatusConflict, "invalid_state", "Chat opens once the booking is paid.")
)

func errRateLimited(msg string, retryAfter time.Duration) error {
	return &httpx.Error{Status: http.StatusTooManyRequests, Code: "rate_limited", Message: msg, RetryAfter: int(retryAfter / time.Second)}
}

type Message struct {
	ID             uuid.UUID `json:"id"`
	ConversationID uuid.UUID `json:"conversation_id"`
	Seq            int64     `json:"seq"`
	SenderID       uuid.UUID `json:"sender_id"`
	ClientMsgID    string    `json:"client_msg_id"`
	Body           string    `json:"body"`
	CreatedAt      time.Time `json:"created_at"`
}

func toMessage(m dbq.Message) Message {
	return Message{ID: m.ID, ConversationID: m.ConversationID, Seq: m.Seq, SenderID: m.SenderID,
		ClientMsgID: m.ClientMsgID, Body: m.Body, CreatedAt: m.CreatedAt.UTC()}
}

type RideRef struct {
	ID         uuid.UUID      `json:"id"`
	OriginName string         `json:"origin_name"`
	DestName   string         `json:"dest_name"`
	DepartAt   time.Time      `json:"depart_at"`
	Status     dbq.RideStatus `json:"status"`
}

type Conversation struct {
	ID            uuid.UUID         `json:"id"`
	Ride          RideRef           `json:"ride"`
	Passenger     users.UserSummary `json:"passenger"`
	Driver        users.UserSummary `json:"driver"`
	LastSeq       int64             `json:"last_seq"`
	LastMessage   *Message          `json:"last_message"`
	LastMessageAt *time.Time        `json:"last_message_at"`
}

func toConversation(r dbq.ListConversationsRow, photos users.Photos) Conversation {
	c := Conversation{
		ID:        r.ID,
		Ride:      RideRef{ID: r.RideID, OriginName: r.OriginName, DestName: r.DestName, DepartAt: r.DepartAt.UTC(), Status: r.RideStatus},
		Passenger: users.UserSummary{ID: r.PassengerID, Name: r.PassengerName, PhotoURL: photos.URL(r.PassengerPhotoKey)},
		Driver:    users.UserSummary{ID: r.DriverID, Name: r.DriverName, PhotoURL: photos.URL(r.DriverPhotoKey)},
		LastSeq:   r.LastSeq,
	}
	if r.LastMessageAt != nil {
		t := r.LastMessageAt.UTC()
		c.LastMessageAt = &t
	}
	if r.MsgID != nil {
		c.LastMessage = &Message{ID: *r.MsgID, ConversationID: r.ID, Seq: r.LastSeq, SenderID: *r.MsgSenderID,
			ClientMsgID: *r.MsgClientMsgID, Body: *r.MsgBody, CreatedAt: r.MsgCreatedAt.UTC()}
	}
	return c
}

type ConversationList struct {
	Items []Conversation `json:"items"`
}

type MessageList struct {
	Items []Message `json:"items"`
}

// SendRequest is POST /conversations/{id}/messages.
type SendRequest struct {
	ClientMsgID string `json:"client_msg_id"`
	Body        string `json:"body"`
}

func (s *SendRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(len(s.ClientMsgID) >= 1 && len(s.ClientMsgID) <= 64, "client_msg_id", "must be 1 to 64 characters")
	n := utf8.RuneCountInString(s.Body)
	v.Check(n >= 1 && n <= 2000, "body", "must be 1 to 2000 characters")
	return v.Err()
}

// frame is what /ws sends to clients.
type frame struct {
	Type    string  `json:"type"`
	Message Message `json:"message"`
}
