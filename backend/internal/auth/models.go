// Package auth signs users in (phone OTP, Google, Apple), rotates refresh tokens,
// logs out, and links a verified phone to the current user.
package auth

import (
	"net/http"
	"regexp"
	"strconv"
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/users"
)

const (
	otpTTL         = 5 * time.Minute
	otpCooldown    = 30 * time.Second
	otpPhonePerH   = 5
	otpIPPerH      = 20
	devOtpCode     = "123456"
	maxSocialName  = 60
	minNonceLength = 16
)

var (
	errOtpExpired     = httpx.E(http.StatusBadRequest, "otp_expired", "This code has expired. Request a new one.")
	errRefresh        = httpx.E(http.StatusUnauthorized, "invalid_refresh_token", "Sign in again.")
	errAccountDeleted = httpx.E(http.StatusForbidden, "account_deleted", "This account has been deleted.")
	errPhoneTaken     = httpx.E(http.StatusConflict, "phone_taken", "This phone number belongs to another account.")
	errIDToken        = httpx.E(http.StatusUnauthorized, "invalid_id_token", "Sign-in failed. Try again.")
)

func errOtpInvalid(attempts int32) error {
	return httpx.E(http.StatusBadRequest, "otp_invalid", "Wrong code. "+strconv.Itoa(5-int(attempts))+" attempts left.")
}

func errRateLimited(wait time.Duration) error {
	s := max(int(wait.Round(time.Second)/time.Second), 1)
	return &httpx.Error{Status: http.StatusTooManyRequests, Code: "rate_limited", Message: "Too many codes requested. Try again later.", RetryAfter: s}
}

var codeRe = regexp.MustCompile(`^[0-9]{6}$`)

func checkPhone(v httpx.Fields, phone string) {
	v.Check(httpx.IsPhone(phone), "phone", "must be an E.164 number like +919812345678")
}

func checkPlatform(v httpx.Fields, p dbq.SessionPlatform) {
	v.Check(p == dbq.SessionPlatformIos || p == dbq.SessionPlatformAndroid, "platform", "must be ios or android")
}

type OtpSendRequest struct {
	Phone string `json:"phone"`
}

func (r *OtpSendRequest) Validate() error {
	v := httpx.Fields{}
	checkPhone(v, r.Phone)
	return v.Err()
}

type OtpSent struct {
	ExpiresInS   int `json:"expires_in_s"`
	ResendAfterS int `json:"resend_after_s"`
}

type OtpVerifyRequest struct {
	Phone    string              `json:"phone"`
	Code     string              `json:"code"`
	Platform dbq.SessionPlatform `json:"platform"`
}

func (r *OtpVerifyRequest) Validate() error {
	v := httpx.Fields{}
	checkPhone(v, r.Phone)
	v.Check(codeRe.MatchString(r.Code), "code", "must be 6 digits")
	checkPlatform(v, r.Platform)
	return v.Err()
}

type PhoneVerifyRequest struct {
	Phone string `json:"phone"`
	Code  string `json:"code"`
}

func (r *PhoneVerifyRequest) Validate() error {
	v := httpx.Fields{}
	checkPhone(v, r.Phone)
	v.Check(codeRe.MatchString(r.Code), "code", "must be 6 digits")
	return v.Err()
}

type SocialRequest struct {
	IDToken  string              `json:"id_token"`
	Nonce    string              `json:"nonce"`
	Platform dbq.SessionPlatform `json:"platform"`
	Name     string              `json:"name"`
}

func (r *SocialRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(r.IDToken != "", "id_token", "required")
	v.Check(len(r.Nonce) >= minNonceLength, "nonce", "must be at least 16 characters")
	checkPlatform(v, r.Platform)
	v.Check(len([]rune(r.Name)) <= maxSocialName, "name", "must be at most 60 characters")
	return v.Err()
}

type RefreshRequest struct {
	RefreshToken string `json:"refresh_token"`
}

func (r *RefreshRequest) Validate() error {
	if r.RefreshToken == "" {
		return httpx.Invalid("refresh_token", "required")
	}
	return nil
}

type TokenPair struct {
	AccessToken      string    `json:"access_token"`
	AccessExpiresAt  time.Time `json:"access_expires_at"`
	RefreshToken     string    `json:"refresh_token"`
	RefreshExpiresAt time.Time `json:"refresh_expires_at"`
}

type AuthResponse struct {
	TokenPair
	User users.Me `json:"user"`
}
