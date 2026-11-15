package auth

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"math/big"
	"net/netip"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

type Service interface {
	SendOtp(ctx context.Context, phone string, ip *netip.Addr) (OtpSent, error)
	VerifyOtp(ctx context.Context, req OtpVerifyRequest) (AuthResponse, error)
	Social(ctx context.Context, provider dbq.AuthProvider, req SocialRequest) (AuthResponse, error)
	Refresh(ctx context.Context, refreshToken string) (TokenPair, error)
	Logout(ctx context.Context, userID, sessionID uuid.UUID) error
	LogoutAll(ctx context.Context, userID uuid.UUID) error
	SendLinkOtp(ctx context.Context, userID uuid.UUID, phone string, ip *netip.Addr) (OtpSent, error)
	VerifyLinkOtp(ctx context.Context, userID uuid.UUID, req PhoneVerifyRequest) (users.Me, error)
}

// SMSSender delivers an OTP code.
type SMSSender interface {
	SendOtp(ctx context.Context, phone, code string) error
}

// LogSMS logs codes instead of sending them. Dev mode only: it writes the code to the log.
type LogSMS struct{ Log *slog.Logger }

func (l LogSMS) SendOtp(_ context.Context, phone, code string) error {
	l.Log.Info("dev sms: otp", slog.String("phone", phone), slog.String("code", code))
	return nil
}

// NoSMS fails every send. shortcut: no SMS provider integrated yet; add one before turning OTP_DEV_MODE off.
type NoSMS struct{}

func (NoSMS) SendOtp(context.Context, string, string) error {
	return errors.New("auth: no SMS provider configured (set OTP_DEV_MODE=true for dev)")
}

// IDTokenVerifier checks a Google or Apple ID token and returns its subject and display name (may be empty).
type IDTokenVerifier interface {
	Verify(ctx context.Context, idToken, nonce string) (sub, name string, err error)
}

type Config struct {
	OtpHMACKey string
	OtpDevMode bool
	SMS        SMSSender
	Google     IDTokenVerifier
	Apple      IDTokenVerifier
	Photos     users.Photos
}

type service struct {
	repo   Repo
	tokens *authn.Tokens
	cfg    Config
}

func NewService(repo Repo, tokens *authn.Tokens, cfg Config) Service {
	return &service{repo: repo, tokens: tokens, cfg: cfg}
}

func (s *service) codeHash(phone, code string) string {
	m := hmac.New(sha256.New, []byte(s.cfg.OtpHMACKey))
	m.Write([]byte(phone + ":" + code))
	return hex.EncodeToString(m.Sum(nil))
}

func hashToken(raw string) string {
	h := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(h[:])
}

func newRefreshToken() (raw, hash string) {
	b := make([]byte, 32)
	_, _ = rand.Read(b) // crypto/rand.Read never fails (Go 1.24+)
	raw = base64.RawURLEncoding.EncodeToString(b)
	return raw, hashToken(raw)
}

func otpLimits(phoneSends int64, lastAt time.Time, ipSends int64) error {
	if wait := otpCooldown - time.Since(lastAt); wait > 0 {
		return errRateLimited(wait)
	}
	if phoneSends >= otpPhonePerH || ipSends >= otpIPPerH {
		// shortcut: Retry-After is the full window, not the exact time the oldest send ages out.
		return errRateLimited(time.Hour)
	}
	return nil
}

func (s *service) sendOtp(ctx context.Context, phone string, purpose dbq.OtpPurpose, ip *netip.Addr) (OtpSent, error) {
	code := devOtpCode
	if !s.cfg.OtpDevMode {
		n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
		if err != nil {
			return OtpSent{}, err
		}
		code = fmt.Sprintf("%06d", n.Int64())
	}
	err := s.repo.CreateOtp(ctx, dbq.InsertOtpChallengeParams{
		ID: uuid.Must(uuid.NewV7()), Phone: phone, Purpose: purpose, CodeHash: s.codeHash(phone, code), RequestIp: ip,
	}, otpLimits)
	if err != nil {
		return OtpSent{}, err
	}
	if err := s.cfg.SMS.SendOtp(ctx, phone, code); err != nil {
		return OtpSent{}, err
	}
	return OtpSent{ExpiresInS: int(otpTTL / time.Second), ResendAfterS: int(otpCooldown / time.Second)}, nil
}

func (s *service) SendOtp(ctx context.Context, phone string, ip *netip.Addr) (OtpSent, error) {
	return s.sendOtp(ctx, phone, dbq.OtpPurposeLogin, ip)
}

func (s *service) authResponse(l Login, refresh string) (AuthResponse, error) {
	tp, err := s.pair(l.User.ID, l.Session, refresh)
	return AuthResponse{TokenPair: tp, User: s.cfg.Photos.ToMe(l.User)}, err
}

func (s *service) pair(userID uuid.UUID, sess dbq.Session, refresh string) (TokenPair, error) {
	access, exp, err := s.tokens.Issue(userID, sess.ID)
	if err != nil {
		return TokenPair{}, err
	}
	return TokenPair{AccessToken: access, AccessExpiresAt: exp, RefreshToken: refresh, RefreshExpiresAt: sess.ExpiresAt.UTC()}, nil
}

func (s *service) VerifyOtp(ctx context.Context, req OtpVerifyRequest) (AuthResponse, error) {
	raw, hash := newRefreshToken()
	l, err := s.repo.LoginPhone(ctx, req.Phone, s.codeHash(req.Phone, req.Code), req.Platform, hash)
	if err != nil {
		return AuthResponse{}, err
	}
	return s.authResponse(l, raw)
}

func (s *service) Social(ctx context.Context, provider dbq.AuthProvider, req SocialRequest) (AuthResponse, error) {
	v := s.cfg.Google
	if provider == dbq.AuthProviderApple {
		v = s.cfg.Apple
	}
	sub, name, err := v.Verify(ctx, req.IDToken, req.Nonce)
	if err != nil {
		return AuthResponse{}, err
	}
	if name == "" {
		name = req.Name
	}
	name = strings.TrimSpace(name)
	if r := []rune(name); len(r) > maxSocialName {
		name = string(r[:maxSocialName])
	}
	raw, hash := newRefreshToken()
	l, err := s.repo.LoginIdentity(ctx, provider, sub, name, req.Platform, hash)
	if err != nil {
		return AuthResponse{}, err
	}
	return s.authResponse(l, raw)
}

func (s *service) Refresh(ctx context.Context, refreshToken string) (TokenPair, error) {
	raw, hash := newRefreshToken()
	sess, err := s.repo.Refresh(ctx, hashToken(refreshToken), hash)
	if err != nil {
		return TokenPair{}, err
	}
	return s.pair(sess.UserID, sess, raw)
}

func (s *service) Logout(ctx context.Context, userID, sessionID uuid.UUID) error {
	return s.repo.Logout(ctx, userID, sessionID)
}

func (s *service) LogoutAll(ctx context.Context, userID uuid.UUID) error {
	return s.repo.LogoutAll(ctx, userID)
}

func (s *service) SendLinkOtp(ctx context.Context, userID uuid.UUID, phone string, ip *netip.Addr) (OtpSent, error) {
	u, found, err := s.repo.UserByPhone(ctx, phone)
	if err != nil {
		return OtpSent{}, err
	}
	if found && u.ID != userID {
		return OtpSent{}, errPhoneTaken
	}
	return s.sendOtp(ctx, phone, dbq.OtpPurposeLinkPhone, ip)
}

func (s *service) VerifyLinkOtp(ctx context.Context, userID uuid.UUID, req PhoneVerifyRequest) (users.Me, error) {
	u, err := s.repo.LinkPhone(ctx, userID, req.Phone, s.codeHash(req.Phone, req.Code))
	if err != nil {
		return users.Me{}, err
	}
	return s.cfg.Photos.ToMe(u), nil
}
