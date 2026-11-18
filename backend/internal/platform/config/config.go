// Package config reads settings from the environment.
package config

import (
	"errors"
	"fmt"
	"os"
	"strings"
)

type Config struct {
	HTTPAddr    string
	DatabaseURL string
	LogLevel    string

	JWTSecret  string // HS256 key for access tokens, 32+ bytes
	OTPHMACKey string // HMAC key for OTP code hashes, 32+ bytes
	OTPDevMode bool   // accept the fixed code 123456 and log instead of sending SMS

	GoogleClientIDs []string // accepted `aud` values for Google ID tokens
	AppleClientIDs  []string // accepted `aud` values for Apple identity tokens (bundle IDs)

	S3Bucket     string // empty: dev presigner (logs, returns a placeholder URL)
	S3Region     string
	S3Endpoint   string // optional, e.g. a local MinIO
	PhotoBaseURL string // public base URL photos are served from; photo_url = base + "/" + key

	GoogleMapsAPIKey string // server-side key for places autocomplete and routes (never sent to the app)
	PlacesDevMode    bool   // dev places provider (fixtures); default true when GoogleMapsAPIKey is empty

	BookingFeeEnabled bool // platform booking fee and checkout; only "true" turns it on

	RazorpayKeyID         string
	RazorpayKeySecret     string
	RazorpayWebhookSecret string

	FCMCredentialsFile string // service account JSON; empty: dev push sender (logs only)

	WorkerEnabled bool // run the jobs worker loop in this process
}

func Load() (Config, error) {
	c := Config{
		HTTPAddr:              env("HTTP_ADDR", ":8081"),
		DatabaseURL:           os.Getenv("DATABASE_URL"),
		LogLevel:              env("LOG_LEVEL", "info"),
		JWTSecret:             os.Getenv("JWT_SECRET"),
		OTPHMACKey:            os.Getenv("OTP_HMAC_KEY"),
		OTPDevMode:            os.Getenv("OTP_DEV_MODE") == "true",
		GoogleClientIDs:       list(os.Getenv("GOOGLE_CLIENT_IDS")),
		AppleClientIDs:        list(os.Getenv("APPLE_CLIENT_IDS")),
		S3Bucket:              os.Getenv("S3_BUCKET"),
		S3Region:              env("S3_REGION", "ap-south-1"),
		S3Endpoint:            os.Getenv("S3_ENDPOINT"),
		PhotoBaseURL:          strings.TrimRight(os.Getenv("PHOTO_BASE_URL"), "/"),
		GoogleMapsAPIKey:      os.Getenv("GOOGLE_MAPS_API_KEY"),
		BookingFeeEnabled:     os.Getenv("BOOKING_FEE_ENABLED") == "true",
		RazorpayKeyID:         os.Getenv("RAZORPAY_KEY_ID"),
		RazorpayKeySecret:     os.Getenv("RAZORPAY_KEY_SECRET"),
		RazorpayWebhookSecret: os.Getenv("RAZORPAY_WEBHOOK_SECRET"),
		FCMCredentialsFile:    os.Getenv("FCM_CREDENTIALS_FILE"),
		WorkerEnabled:         env("WORKER_ENABLED", "true") == "true",
	}
	c.PlacesDevMode = placesDevMode(os.Getenv("PLACES_DEV_MODE"), c.GoogleMapsAPIKey)
	var errs []error
	if c.DatabaseURL == "" {
		errs = append(errs, errors.New("DATABASE_URL is required"))
	}
	if len(c.JWTSecret) < 32 {
		errs = append(errs, errors.New("JWT_SECRET must be at least 32 bytes"))
	}
	if !c.PlacesDevMode && c.GoogleMapsAPIKey == "" {
		errs = append(errs, errors.New("PLACES_DEV_MODE=false needs GOOGLE_MAPS_API_KEY"))
	}
	if len(c.OTPHMACKey) < 32 {
		errs = append(errs, errors.New("OTP_HMAC_KEY must be at least 32 bytes"))
	}
	if err := errors.Join(errs...); err != nil {
		return c, fmt.Errorf("config: %w", err)
	}
	return c, nil
}

// placesDevMode: an explicit "true"/"false" wins; unset means dev mode unless a maps key is set.
func placesDevMode(v, key string) bool {
	switch v {
	case "true":
		return true
	case "false":
		return false
	}
	return key == ""
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func list(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}
