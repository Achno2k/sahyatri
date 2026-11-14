// Command api runs the HTTP API and the jobs worker loop in one process.
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/config"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/platform/logger"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
	"github.com/Achno2k/sahyatri/backend/internal/search"
)

func main() {
	if err := run(); err != nil {
		slog.Error("api exited", slog.String("err", err.Error()))
		os.Exit(1)
	}
}

func run() error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	var level slog.Level
	if err := level.UnmarshalText([]byte(cfg.LogLevel)); err != nil {
		return err
	}
	log := logger.New(level)
	slog.SetDefault(log)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	pool, err := db.Open(ctx, cfg.DatabaseURL)
	if err != nil {
		return err
	}
	defer pool.Close()

	worker := jobs.NewWorker(pool, log)
	srv := &http.Server{Addr: cfg.HTTPAddr, Handler: newRouter(cfg, pool, log, worker), ReadHeaderTimeout: 10 * time.Second}

	workerDone := make(chan struct{})
	go func() {
		defer close(workerDone)
		if cfg.WorkerEnabled {
			worker.Run(ctx)
		}
	}()

	errc := make(chan error, 1)
	go func() {
		log.Info("listening", slog.String("addr", cfg.HTTPAddr))
		errc <- srv.ListenAndServe()
	}()
	select {
	case err := <-errc:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
	case <-ctx.Done():
	}
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	err = srv.Shutdown(shutdownCtx)
	stop()
	<-workerDone
	return err
}

// newRouter wires every module under /v1. Modules register their job handlers on worker.
func newRouter(cfg config.Config, pool *pgxpool.Pool, log *slog.Logger, worker *jobs.Worker) http.Handler {
	tokens := authn.NewTokens(cfg.JWTSecret)
	_ = worker
	if os.Getenv("PLACES_DEV_MODE") == "false" {
		log.Warn("PLACES_DEV_MODE=false but only the dev places provider exists; using it")
	}
	placesSvc := places.NewDev(places.NewDevRepo())
	ridesSvc := rides.NewService(rides.NewRepo(pool), placesSvc, cfg.PhotoBaseURL)
	searchSvc := search.NewService(search.NewRepo(pool), cfg.PhotoBaseURL)

	r := chi.NewRouter()
	// No RealIP: X-Forwarded-For is client-controlled and would let callers dodge the per-IP OTP limit.
	// shortcut: RemoteAddr is the client IP only without a proxy; trust the proxy's header when one is added.
	r.Use(middleware.RequestID, logger.Middleware(log), httpx.Recoverer)
	r.NotFound(httpx.NotFound)
	r.MethodNotAllowed(httpx.MethodNotAllowed)

	r.Get("/healthz", httpx.Handle(func(r *http.Request) (httpx.Response, error) {
		if err := pool.Ping(r.Context()); err != nil {
			return httpx.Response{}, err
		}
		return httpx.OK(map[string]string{"status": "ok"}), nil
	}))

	r.Route("/v1", func(v1 chi.Router) {
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			places.Mount(authed, placesSvc)
			rides.Mount(authed, ridesSvc, rides.Onboarded(pool))
			search.Mount(authed, searchSvc)
		})
	})
	return r
}
