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

	"github.com/Achno2k/sahyatri/backend/internal/appconfig"
	"github.com/Achno2k/sahyatri/backend/internal/auth"
	"github.com/Achno2k/sahyatri/backend/internal/bookings"
	"github.com/Achno2k/sahyatri/backend/internal/chat"
	"github.com/Achno2k/sahyatri/backend/internal/notifications"
	"github.com/Achno2k/sahyatri/backend/internal/payments"
	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/config"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/platform/jobs"
	"github.com/Achno2k/sahyatri/backend/internal/platform/logger"
	"github.com/Achno2k/sahyatri/backend/internal/ratings"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
	"github.com/Achno2k/sahyatri/backend/internal/search"
	"github.com/Achno2k/sahyatri/backend/internal/trip"
	"github.com/Achno2k/sahyatri/backend/internal/users"
	"github.com/Achno2k/sahyatri/backend/internal/vehicles"
)

func main() {
	if err := run(); err != nil {
		slog.Error("api exited", slog.String("err", err.Error()))
		os.Exit(1)
	}
}

func run() error {
	// pgx decodes timestamptz in time.Local; the API contract is RFC 3339 UTC everywhere.
	time.Local = time.UTC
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
	var placesProvider places.Provider = places.NewDev(places.NewDevRepo())
	if !cfg.PlacesDevMode {
		placesProvider = places.NewGoogle(cfg.GoogleMapsAPIKey, log)
	}
	placesSvc := places.NewService(placesProvider, places.NewQuoteRepo(pool))
	ridesSvc := rides.NewService(rides.NewRepo(pool), placesSvc, cfg.PhotoBaseURL, cfg.BookingFeeEnabled)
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

	photos := users.Photos{BaseURL: cfg.PhotoBaseURL}
	var sms auth.SMSSender = auth.NoSMS{}
	if cfg.OTPDevMode {
		sms = auth.LogSMS{Log: log}
	}
	var presigner users.Presigner = users.DevPresigner{Log: log}
	if cfg.S3Bucket != "" {
		s3p, err := users.NewS3Presigner(context.Background(), cfg.S3Bucket, cfg.S3Region, cfg.S3Endpoint)
		if err != nil {
			panic("s3 presigner: " + err.Error()) // startup only; never serve with a broken upload config
		}
		presigner = s3p
	}
	hub := chat.NewHub()
	notifications.Register(worker, notifications.NewService(notifications.NewRepo(pool), notifications.LogSender{Log: log}))
	authSvc := auth.NewService(auth.NewRepo(pool), tokens, auth.Config{
		OtpHMACKey: cfg.OTPHMACKey, OtpDevMode: cfg.OTPDevMode, SMS: sms, Photos: photos,
		Google: auth.GoogleVerifier(cfg.GoogleClientIDs), Apple: auth.AppleVerifier(cfg.AppleClientIDs),
	})
	// bookings + payments (be-book)
	var gw payments.Gateway = payments.NewRazorpay(cfg.RazorpayKeyID, cfg.RazorpayKeySecret)
	if os.Getenv("PAYMENTS_DEV_MODE") == "true" { // fail closed: only an explicit "true" accepts fake payments
		gw = payments.Dev{OrderAmount: payments.DevOrderAmount(pool)}
	}
	bookingSvc := bookings.NewService(bookings.NewRepo(pool), gw, cfg.PhotoBaseURL, cfg.BookingFeeEnabled, ridesSvc, hub)
	paymentsRepo := payments.NewRepo(pool)
	paymentSvc := payments.NewService(paymentsRepo, gw, bookingSvc, cfg.RazorpayWebhookSecret, log)
	worker.Register(bookings.JobExpireCheckout, bookingSvc.ExpireCheckout)
	worker.Register(bookings.JobExpireApproval, bookingSvc.ExpireApproval)
	worker.Register(bookings.JobCompleteRide, bookingSvc.CompleteRideJob)
	worker.Register(payments.JobSubmitRefund, paymentSvc.SubmitRefund)
	worker.Register(payments.JobReconcilePayments, paymentSvc.Reconcile)
	if err := payments.StartReconcile(context.Background(), paymentsRepo); err != nil {
		log.Error("payments: reconcile seed", slog.String("err", err.Error()))
	}

	// trip (be-live)
	chatSvc := chat.NewService(chat.NewRepo(pool), hub, photos)
	tripRepo := trip.NewRepo(pool)
	tripSvc := trip.NewService(tripRepo, ridesSvc, chatSvc, hub, photos)
	trip.Register(worker, tripSvc)
	if err := trip.StartPurge(context.Background(), tripRepo); err != nil {
		log.Error("trip: purge seed", slog.String("err", err.Error()))
	}

	r.Route("/v1", func(v1 chi.Router) {
		appconfig.Mount(v1, appconfig.Config{BookingFeeEnabled: cfg.BookingFeeEnabled})
		payments.Mount(v1, payments.NewHandler(paymentSvc))
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			auth.Mount(v1, authed, authSvc)
			users.Mount(authed, users.NewService(users.NewRepo(pool), photos, presigner))
			vehicles.Mount(authed, vehicles.NewService(vehicles.NewRepo(pool)))
			places.Mount(authed, placesSvc)
			rides.Mount(authed, ridesSvc, users.OnboardedFunc(pool))
			search.Mount(authed, searchSvc)
			chat.Mount(v1, authed, chatSvc, hub, tokens, users.OnboardedFunc(pool))
			trip.Mount(authed, tripSvc)
			ratings.Mount(authed, worker, ratings.NewService(ratings.NewRepo(pool)))
			bookings.Mount(authed, bookings.NewHandler(bookingSvc),
				authn.RequireOnboarded(users.OnboardedFunc(pool)), os.Getenv("DEV_ENDPOINTS") == "true")
		})
	})
	return r
}
