package chat

import (
	"context"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

type Service interface {
	Open(ctx context.Context, rideID, passengerID uuid.UUID) (Conversation, error)
	// OpenForBooking lets either side of a booking open its conversation.
	OpenForBooking(ctx context.Context, callerID, bookingID uuid.UUID) (Conversation, error)
	List(ctx context.Context, userID uuid.UUID) (ConversationList, error)
	Messages(ctx context.Context, userID, convID uuid.UUID, afterSeq int64, limit int) (MessageList, error)
	// Send stores a message and pushes it to both parties' sockets after commit. created is false for a repeat.
	Send(ctx context.Context, senderID, convID uuid.UUID, req SendRequest) (msg Message, created bool, err error)
}

type service struct {
	repo   Repo
	hub    *Hub
	photos users.Photos
}

func NewService(repo Repo, hub *Hub, photos users.Photos) Service {
	return &service{repo: repo, hub: hub, photos: photos}
}

func (s *service) Open(ctx context.Context, rideID, passengerID uuid.UUID) (Conversation, error) {
	id, err := s.repo.Open(ctx, rideID, passengerID)
	if err != nil {
		return Conversation{}, err
	}
	return s.byID(ctx, passengerID, id)
}

func (s *service) OpenForBooking(ctx context.Context, callerID, bookingID uuid.UUID) (Conversation, error) {
	id, passengerID, err := s.repo.OpenForBooking(ctx, callerID, bookingID)
	if err != nil {
		return Conversation{}, err
	}
	return s.byID(ctx, passengerID, id)
}

// byID loads one conversation as its passenger, who always sees it (the driver only once it has a message).
func (s *service) byID(ctx context.Context, passengerID, id uuid.UUID) (Conversation, error) {
	rows, err := s.repo.List(ctx, passengerID, &id)
	if err != nil {
		return Conversation{}, err
	}
	if len(rows) == 0 {
		return Conversation{}, httpx.ErrNotFound
	}
	return toConversation(rows[0], s.photos), nil
}

func (s *service) List(ctx context.Context, userID uuid.UUID) (ConversationList, error) {
	rows, err := s.repo.List(ctx, userID, nil)
	if err != nil {
		return ConversationList{}, err
	}
	out := ConversationList{Items: make([]Conversation, 0, len(rows))}
	for _, r := range rows {
		out.Items = append(out.Items, toConversation(r, s.photos))
	}
	return out, nil
}

func (s *service) Messages(ctx context.Context, userID, convID uuid.UUID, afterSeq int64, limit int) (MessageList, error) {
	rows, err := s.repo.Messages(ctx, userID, convID, afterSeq, limit)
	if err != nil {
		return MessageList{}, err
	}
	out := MessageList{Items: make([]Message, 0, len(rows))}
	for _, m := range rows {
		out.Items = append(out.Items, toMessage(m))
	}
	return out, nil
}

func (s *service) Send(ctx context.Context, senderID, convID uuid.UUID, req SendRequest) (Message, bool, error) {
	sent, err := s.repo.Send(ctx, senderID, convID, req.ClientMsgID, req.Body)
	if err != nil {
		return Message{}, false, err
	}
	m := toMessage(sent.Message)
	if sent.Created {
		s.hub.Publish(frame{Type: "message", Message: m}, sent.PassengerID, sent.DriverID)
	}
	return m, sent.Created, nil
}
