// Package authn issues and checks access JWTs and provides the auth and onboarding middleware.
package authn

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

const (
	Issuer    = "sahyatri"
	Audience  = "sahyatri-app"
	AccessTTL = 15 * time.Minute
)

// Claims identify the acting user and session.
type Claims struct {
	UserID    uuid.UUID
	SessionID uuid.UUID
	ExpiresAt time.Time
}

// Tokens signs and verifies access JWTs (HS256; claims sub, sid, iss, aud, exp).
type Tokens struct {
	secret []byte
	now    func() time.Time
}

func NewTokens(secret string) *Tokens {
	return &Tokens{secret: []byte(secret), now: time.Now}
}

type jwtClaims struct {
	SID string `json:"sid"`
	jwt.RegisteredClaims
}

// Issue returns a signed access token and its expiry.
func (t *Tokens) Issue(userID, sessionID uuid.UUID) (string, time.Time, error) {
	now := t.now()
	exp := now.Add(AccessTTL).Truncate(time.Second)
	tok := jwt.NewWithClaims(jwt.SigningMethodHS256, jwtClaims{
		SID: sessionID.String(),
		RegisteredClaims: jwt.RegisteredClaims{
			Subject:   userID.String(),
			Issuer:    Issuer,
			Audience:  jwt.ClaimStrings{Audience},
			ExpiresAt: jwt.NewNumericDate(exp),
			IssuedAt:  jwt.NewNumericDate(now),
		},
	})
	s, err := tok.SignedString(t.secret)
	return s, exp.UTC(), err
}

// Parse verifies signature, algorithm, issuer, audience and expiry.
func (t *Tokens) Parse(s string) (Claims, error) {
	var c jwtClaims
	_, err := jwt.ParseWithClaims(s, &c, func(*jwt.Token) (any, error) { return t.secret, nil },
		jwt.WithValidMethods([]string{"HS256"}),
		jwt.WithIssuer(Issuer),
		jwt.WithAudience(Audience),
		jwt.WithExpirationRequired(),
		jwt.WithTimeFunc(t.now),
	)
	if err != nil {
		return Claims{}, err
	}
	uid, err1 := uuid.Parse(c.Subject)
	sid, err2 := uuid.Parse(c.SID)
	if err := errors.Join(err1, err2); err != nil {
		return Claims{}, err
	}
	return Claims{UserID: uid, SessionID: sid, ExpiresAt: c.ExpiresAt.Time}, nil
}

type ctxKey struct{}

// FromContext returns the claims set by Middleware.
func FromContext(ctx context.Context) (Claims, bool) {
	c, ok := ctx.Value(ctxKey{}).(Claims)
	return c, ok
}

// WithClaims stores claims in ctx (used by Middleware and tests).
func WithClaims(ctx context.Context, c Claims) context.Context {
	return context.WithValue(ctx, ctxKey{}, c)
}

// User returns the acting user's claims. Only call it behind Middleware.
func User(r *http.Request) Claims {
	c, _ := FromContext(r.Context())
	return c
}

// Middleware requires a valid Bearer access token. Sessions are not looked up:
// a revoked session's access token stays valid until it expires (max 15 min).
func (t *Tokens) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || raw == "" {
			httpx.WriteError(w, r, httpx.ErrUnauthorized)
			return
		}
		c, err := t.Parse(raw)
		if err != nil {
			httpx.WriteError(w, r, httpx.ErrUnauthorized)
			return
		}
		next.ServeHTTP(w, r.WithContext(WithClaims(r.Context(), c)))
	})
}

// OnboardedFunc reports whether the user has onboarded_at set.
type OnboardedFunc func(ctx context.Context, userID uuid.UUID) (bool, error)

// RequireOnboarded blocks users without onboarded_at (403 onboarding_required).
// Use it on publish, request and chat routes, behind Middleware.
func RequireOnboarded(onboarded OnboardedFunc) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ok, err := onboarded(r.Context(), User(r).UserID)
			if err != nil {
				httpx.WriteError(w, r, err)
				return
			}
			if !ok {
				httpx.WriteError(w, r, httpx.ErrOnboardingRequired)
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}
