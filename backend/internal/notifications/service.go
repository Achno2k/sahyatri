package notifications

import (
	"context"
	"log/slog"
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
)

// Enqueue schedules a push in the caller's transaction, so it is sent only if the change commits.
func Enqueue(ctx context.Context, tx dbq.DBTX, p Push) error {
	if p.Data == nil {
		p.Data = map[string]string{}
	}
	return jobs.Enqueue(ctx, tx, KindSendPush, p, time.Now())
}

// Sender delivers one push to one device token.
type Sender interface {
	Send(ctx context.Context, token string, p Push) error
}

// LogSender only logs. shortcut: FCM sender not built yet; add it when FCM_CREDENTIALS_FILE is set.
type LogSender struct{ Log *slog.Logger }

func (l LogSender) Send(_ context.Context, _ string, p Push) error {
	l.Log.Info("dev push", slog.String("user_id", p.UserID.String()), slog.String("title", p.Title), slog.String("body", p.Body))
	return nil
}

type Service interface {
	Send(ctx context.Context, p Push) error
}

type service struct {
	repo   Repo
	sender Sender
}

func NewService(repo Repo, sender Sender) Service { return service{repo, sender} }

// Send pushes to every live session. A retry may resend to devices that already got it; pushes are best effort.
func (s service) Send(ctx context.Context, p Push) error {
	tokens, err := s.repo.Tokens(ctx, p.UserID)
	if err != nil {
		return err
	}
	for _, t := range tokens {
		if err := s.sender.Send(ctx, t, p); err != nil {
			return err
		}
	}
	return nil
}
