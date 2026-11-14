package chat

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/notifications"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Sent is a stored message and the two parties of its conversation.
type Sent struct {
	Message     dbq.Message
	Created     bool // false when client_msg_id repeated an earlier send
	PassengerID uuid.UUID
	DriverID    uuid.UUID
}

// Repo is the chat store. Conversations the user is not a party to are httpx.ErrNotFound.
type Repo interface {
	// Open returns the passenger's conversation for the ride, creating it if needed.
	Open(ctx context.Context, rideID, passengerID uuid.UUID) (uuid.UUID, error)
	// OpenForBooking returns the conversation of the booking's ride and passenger, creating it if needed,
	// and the passenger's ID. The caller must be that passenger or the ride's driver.
	OpenForBooking(ctx context.Context, callerID, bookingID uuid.UUID) (convID, passengerID uuid.UUID, err error)
	// List returns the user's conversations, or only conversation id when id is set.
	List(ctx context.Context, userID uuid.UUID, id *uuid.UUID) ([]dbq.ListConversationsRow, error)
	Messages(ctx context.Context, userID, convID uuid.UUID, afterSeq int64, limit int) ([]dbq.Message, error)
	Send(ctx context.Context, senderID, convID uuid.UUID, clientMsgID, body string) (Sent, error)
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (r pgRepo) Open(ctx context.Context, rideID, passengerID uuid.UUID) (uuid.UUID, error) {
	var id uuid.UUID
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		ride, err := q.GetChatRide(ctx, rideID)
		if db.IsNoRows(err) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		if ride.DriverID == passengerID {
			return errOwnRide
		}
		id, err = getOrCreate(ctx, q, rideID, passengerID)
		return err
	})
	return id, err
}

// getOrCreate returns the (ride, passenger) conversation, creating it within the passenger's daily limit.
// Both open routes go through it inside a transaction, so the passenger lock serializes them.
func getOrCreate(ctx context.Context, q *dbq.Queries, rideID, passengerID uuid.UUID) (uuid.UUID, error) {
	if err := q.LockChatPassenger(ctx, passengerID.String()); err != nil {
		return uuid.Nil, err
	}
	id, err := q.GetConversationID(ctx, dbq.GetConversationIDParams{RideID: rideID, PassengerID: passengerID})
	if !db.IsNoRows(err) {
		return id, err
	}
	n, err := q.CountConversationsSince(ctx, passengerID)
	if err != nil {
		return uuid.Nil, err
	}
	if n >= maxNewConversationsPerDay {
		// shortcut: Retry-After is the full window, not when the oldest conversation ages out.
		return uuid.Nil, errRateLimited("Too many new conversations today. Try again tomorrow.", 24*time.Hour)
	}
	id = uuid.Must(uuid.NewV7())
	return id, q.InsertConversation(ctx, dbq.InsertConversationParams{ID: id, RideID: rideID, PassengerID: passengerID})
}

func (r pgRepo) OpenForBooking(ctx context.Context, callerID, bookingID uuid.UUID) (uuid.UUID, uuid.UUID, error) {
	var id, passengerID uuid.UUID
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		b, err := q.GetChatBooking(ctx, bookingID)
		if db.IsNoRows(err) || (err == nil && callerID != b.PassengerID && callerID != b.DriverID) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		switch b.Status {
		case dbq.BookingStatusPendingApproval, dbq.BookingStatusConfirmed, dbq.BookingStatusCompleted:
		default:
			return errInvalidState
		}
		passengerID = b.PassengerID
		id, err = getOrCreate(ctx, q, b.RideID, b.PassengerID)
		return err
	})
	return id, passengerID, err
}

func (r pgRepo) List(ctx context.Context, userID uuid.UUID, id *uuid.UUID) ([]dbq.ListConversationsRow, error) {
	return dbq.New(r.pool).ListConversations(ctx, dbq.ListConversationsParams{UserID: userID, ID: id})
}

func (r pgRepo) Messages(ctx context.Context, userID, convID uuid.UUID, afterSeq int64, limit int) ([]dbq.Message, error) {
	q := dbq.New(r.pool)
	p, err := q.GetConversationParties(ctx, convID)
	if db.IsNoRows(err) || (err == nil && userID != p.PassengerID && userID != p.DriverID) {
		return nil, httpx.ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	return q.ListMessages(ctx, dbq.ListMessagesParams{ConversationID: convID, Seq: afterSeq, Limit: int32(limit)})
}

func (r pgRepo) Send(ctx context.Context, senderID, convID uuid.UUID, clientMsgID, body string) (Sent, error) {
	var out Sent
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		c, err := q.LockConversation(ctx, convID)
		if db.IsNoRows(err) || (err == nil && senderID != c.PassengerID && senderID != c.DriverID) {
			return httpx.ErrNotFound
		}
		if err != nil {
			return err
		}
		out.PassengerID, out.DriverID = c.PassengerID, c.DriverID
		out.Message, err = q.GetMessageByClientID(ctx, dbq.GetMessageByClientIDParams{ConversationID: convID, SenderID: senderID, ClientMsgID: clientMsgID})
		if !db.IsNoRows(err) {
			return err // nil: a repeat send returns the stored message
		}
		if err := q.LockChatSender(ctx, senderID.String()); err != nil {
			return err
		}
		n, err := q.CountMessagesSince(ctx, senderID)
		if err != nil {
			return err
		}
		if n >= maxMessagesPerMinute {
			return errRateLimited("You are sending messages too fast. Wait a minute.", time.Minute)
		}
		seq := c.LastSeq + 1
		out.Message, err = q.InsertMessage(ctx, dbq.InsertMessageParams{
			ID: uuid.Must(uuid.NewV7()), ConversationID: convID, Seq: seq, SenderID: senderID, ClientMsgID: clientMsgID, Body: body,
		})
		if err != nil {
			return err
		}
		out.Created = true
		if err := q.SetConversationLast(ctx, dbq.SetConversationLastParams{ID: convID, LastSeq: seq, LastMessageAt: &out.Message.CreatedAt}); err != nil {
			return err
		}
		to := c.DriverID
		if senderID == c.DriverID {
			to = c.PassengerID
		}
		preview := []rune(body)
		if len(preview) > 100 {
			preview = preview[:100]
		}
		return notifications.Enqueue(ctx, tx, notifications.Push{UserID: to, Title: "New message", Body: string(preview),
			Data: map[string]string{"type": "message", "conversation_id": convID.String()}})
	})
	return out, err
}
