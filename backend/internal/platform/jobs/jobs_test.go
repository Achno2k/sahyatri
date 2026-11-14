package jobs

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
)

func TestBackoff(t *testing.T) {
	for n, want := range map[int]time.Duration{0: 2 * time.Second, 1: 2 * time.Second, 3: 8 * time.Second, 11: 2048 * time.Second, 12: time.Hour, 40: time.Hour} {
		if got := Backoff(n); got != want {
			t.Errorf("Backoff(%d) = %v, want %v", n, got, want)
		}
	}
}

func TestOutcomeCtx(t *testing.T) {
	parent, cancelParent := context.WithCancel(context.Background())
	ctx, cancel := outcomeCtx(parent)
	defer cancel()
	cancelParent()
	if ctx.Err() != nil {
		t.Fatal("outcome ctx cancelled with its parent")
	}
	if dl, ok := ctx.Deadline(); !ok || time.Until(dl) > 10*time.Second {
		t.Fatalf("outcome ctx deadline %v %v", dl, ok)
	}
}

func TestWorker(t *testing.T) {
	pool := testdb.New(t)
	ctx := context.Background()
	w := NewWorker(pool, slog.New(slog.NewTextHandler(io.Discard, nil)))

	var got []string
	fail := true
	w.Register("echo", func(_ context.Context, p json.RawMessage) error {
		var v struct{ Msg string }
		_ = json.Unmarshal(p, &v)
		got = append(got, v.Msg)
		return nil
	})
	w.Register("flaky", func(context.Context, json.RawMessage) error {
		if fail {
			return errors.New("try later")
		}
		return nil
	})

	if ran, err := w.RunOnce(ctx); ran || err != nil {
		t.Fatalf("empty queue: ran=%v err=%v", ran, err)
	}
	now := time.Now()
	must(t, Enqueue(ctx, pool, "echo", map[string]string{"msg": "later"}, now.Add(time.Hour)))
	must(t, Enqueue(ctx, pool, "echo", map[string]string{"msg": "now"}, now.Add(-time.Second)))
	must(t, Enqueue(ctx, pool, "flaky", struct{}{}, now.Add(-time.Second)))
	must(t, Enqueue(ctx, pool, "unknown", struct{}{}, now.Add(-time.Second)))

	for i := 0; i < 3; i++ {
		if _, err := w.RunOnce(ctx); err != nil {
			t.Fatal(err)
		}
	}
	if ran, _ := w.RunOnce(ctx); ran {
		t.Fatal("ran a job that is not due")
	}
	if len(got) != 1 || got[0] != "now" {
		t.Fatalf("echo ran with %v", got)
	}

	var attempts int
	var lastErr *string
	var runAt time.Time
	var done *time.Time
	must(t, pool.QueryRow(ctx, `SELECT attempts, last_error, run_at, done_at FROM jobs WHERE kind = 'flaky'`).Scan(&attempts, &lastErr, &runAt, &done))
	if attempts != 1 || lastErr == nil || *lastErr != "try later" || done != nil || runAt.Before(now) {
		t.Fatalf("flaky after failure: attempts=%d err=%v run_at=%v done=%v", attempts, lastErr, runAt, done)
	}
	must(t, pool.QueryRow(ctx, `SELECT last_error FROM jobs WHERE kind = 'unknown'`).Scan(&lastErr))
	if lastErr == nil {
		t.Fatal("unknown kind recorded no error")
	}

	// Make it due again and succeed.
	fail = false
	_, err := pool.Exec(ctx, `UPDATE jobs SET run_at = now() - interval '1 second' WHERE kind = 'flaky'`)
	must(t, err)
	_, _ = pool.Exec(ctx, `UPDATE jobs SET run_at = now() + interval '1 hour' WHERE kind = 'unknown'`)
	if ran, err := w.RunOnce(ctx); !ran || err != nil {
		t.Fatalf("retry: ran=%v err=%v", ran, err)
	}
	must(t, pool.QueryRow(ctx, `SELECT done_at FROM jobs WHERE kind = 'flaky'`).Scan(&done))
	if done == nil {
		t.Fatal("flaky not done after success")
	}
}

// A job claimed by one worker is skipped by another until its lock is 5 minutes old.
func TestClaimSkipsLocked(t *testing.T) {
	pool := testdb.New(t)
	ctx := context.Background()
	id := uuid.Must(uuid.NewV7())
	_, err := pool.Exec(ctx, `INSERT INTO jobs (id, kind, run_at, locked_at) VALUES ($1, 'x', now(), now())`, id)
	must(t, err)
	w := NewWorker(pool, slog.New(slog.NewTextHandler(io.Discard, nil)))
	w.Register("x", func(context.Context, json.RawMessage) error { return nil })
	if ran, _ := w.RunOnce(ctx); ran {
		t.Fatal("claimed a freshly locked job")
	}
	_, err = pool.Exec(ctx, `UPDATE jobs SET locked_at = now() - interval '6 minutes' WHERE id = $1`, id)
	must(t, err)
	if ran, err := w.RunOnce(ctx); !ran || err != nil {
		t.Fatalf("abandoned job not reclaimed: %v %v", ran, err)
	}
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
