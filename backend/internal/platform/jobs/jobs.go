// Package jobs is the Postgres-backed job queue: Enqueue inside a module's transaction,
// and one Worker loop per process claims due jobs with FOR UPDATE SKIP LOCKED.
package jobs

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

// Handler runs one job. It must be idempotent: a job can run more than once
// (a crash after the work but before CompleteJob, or an abandoned lock).
type Handler func(ctx context.Context, payload json.RawMessage) error

// Enqueue schedules a job. Pass a dbq.DBTX that is the caller's transaction so the job
// commits or rolls back with the change that caused it.
func Enqueue(ctx context.Context, tx dbq.DBTX, kind string, payload any, runAt time.Time) error {
	b, err := json.Marshal(payload)
	if err != nil {
		return fmt.Errorf("jobs: marshal %s payload: %w", kind, err)
	}
	return dbq.New(tx).EnqueueJob(ctx, dbq.EnqueueJobParams{ID: uuid.Must(uuid.NewV7()), Kind: kind, Payload: b, RunAt: runAt})
}

// Worker polls for due jobs and runs their handlers one at a time.
type Worker struct {
	q        *dbq.Queries
	log      *slog.Logger
	handlers map[string]Handler
	Poll     time.Duration
	now      func() time.Time
}

func NewWorker(conn dbq.DBTX, log *slog.Logger) *Worker {
	return &Worker{q: dbq.New(conn), log: log, handlers: map[string]Handler{}, Poll: time.Second, now: time.Now}
}

// Register sets the handler for a job kind. Call before Run.
func (w *Worker) Register(kind string, h Handler) { w.handlers[kind] = h }

// Run loops until ctx is cancelled. It drains due jobs, then sleeps Poll.
func (w *Worker) Run(ctx context.Context) {
	for {
		ran, err := w.RunOnce(ctx)
		if err != nil {
			w.log.Error("jobs: claim", slog.String("err", err.Error()))
		}
		if ran && err == nil {
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(w.Poll):
		}
	}
}

// RunOnce claims and runs at most one due job. It reports whether a job was claimed.
// A handler error is recorded on the job and retried with backoff; it is not returned.
func (w *Worker) RunOnce(ctx context.Context) (bool, error) {
	j, err := w.q.ClaimJob(ctx)
	if err != nil {
		if db.IsNoRows(err) {
			return false, nil
		}
		return false, err
	}
	log := w.log.With(slog.String("job_id", j.ID.String()), slog.String("kind", j.Kind), slog.Int("attempt", int(j.Attempts)))
	runErr := w.run(ctx, j.Kind, j.Payload)
	ctx, cancel := outcomeCtx(ctx)
	defer cancel()
	if runErr == nil {
		return true, w.q.CompleteJob(ctx, j.ID)
	}
	next := w.now().Add(Backoff(int(j.Attempts)))
	log.Warn("jobs: failed, will retry", slog.String("err", runErr.Error()), slog.Time("run_at", next))
	msg := runErr.Error()
	return true, w.q.RetryJob(ctx, dbq.RetryJobParams{ID: j.ID, LastError: &msg, RunAt: next})
}

func (w *Worker) run(ctx context.Context, kind string, payload []byte) (err error) {
	h, ok := w.handlers[kind]
	if !ok {
		return fmt.Errorf("no handler for kind %q", kind)
	}
	defer func() {
		if p := recover(); p != nil {
			err = fmt.Errorf("panic: %v", p)
		}
	}()
	return h(ctx, payload)
}

// outcomeCtx outlives a shutdown cancel (else the job stays locked for 5 minutes) but is bounded,
// so a stuck database cannot hang process exit.
func outcomeCtx(parent context.Context) (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.WithoutCancel(parent), 10*time.Second)
}

// Backoff is the delay before retry n (n = attempts so far, from 1): 2^n seconds, capped at 1 hour.
func Backoff(n int) time.Duration {
	if n < 1 {
		n = 1
	}
	if n > 12 { // 2^12 s > 1 h
		return time.Hour
	}
	return min(time.Duration(1<<n)*time.Second, time.Hour)
}
