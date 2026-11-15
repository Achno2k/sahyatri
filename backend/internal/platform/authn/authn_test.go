package authn

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
)

const secret = "0123456789abcdef0123456789abcdef"

func TestIssueParse(t *testing.T) {
	tk := NewTokens(secret)
	uid, sid := uuid.New(), uuid.New()
	s, exp, err := tk.Issue(uid, sid)
	if err != nil {
		t.Fatal(err)
	}
	if d := time.Until(exp); d < 14*time.Minute || d > 15*time.Minute {
		t.Fatalf("expiry in %v", d)
	}
	c, err := tk.Parse(s)
	if err != nil || c.UserID != uid || c.SessionID != sid {
		t.Fatalf("parse: %+v %v", c, err)
	}

	if _, err := NewTokens(secret + "x").Parse(s); err == nil {
		t.Fatal("accepted token signed with another key")
	}
	late := NewTokens(secret)
	late.now = func() time.Time { return time.Now().Add(16 * time.Minute) }
	if _, err := late.Parse(s); err == nil {
		t.Fatal("accepted expired token")
	}
	none, _ := jwt.NewWithClaims(jwt.SigningMethodNone, jwt.MapClaims{"sub": uid.String(), "sid": sid.String(),
		"iss": Issuer, "aud": Audience, "exp": time.Now().Add(time.Hour).Unix()}).SignedString(jwt.UnsafeAllowNoneSignatureType)
	if _, err := tk.Parse(none); err == nil {
		t.Fatal("accepted alg none")
	}
	wrongAud, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{"sub": uid.String(), "sid": sid.String(),
		"iss": Issuer, "aud": "other", "exp": time.Now().Add(time.Hour).Unix()}).SignedString([]byte(secret))
	if _, err := tk.Parse(wrongAud); err == nil {
		t.Fatal("accepted wrong audience")
	}
}

func TestMiddleware(t *testing.T) {
	tk := NewTokens(secret)
	uid := uuid.New()
	good, _, _ := tk.Issue(uid, uuid.New())
	var seen uuid.UUID
	h := tk.Middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { seen = User(r).UserID }))
	for _, hdr := range []string{"", "Bearer ", "Basic x", "Bearer garbage"} {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest("GET", "/", nil)
		req.Header.Set("Authorization", hdr)
		h.ServeHTTP(rec, req)
		if rec.Code != 401 {
			t.Fatalf("%q: status %d", hdr, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/", nil)
	req.Header.Set("Authorization", "Bearer "+good)
	h.ServeHTTP(rec, req)
	if rec.Code != 200 || seen != uid {
		t.Fatalf("status %d user %v", rec.Code, seen)
	}
}

func TestRequireOnboarded(t *testing.T) {
	onboarded := map[uuid.UUID]bool{}
	mw := RequireOnboarded(func(_ context.Context, id uuid.UUID) (bool, error) { return onboarded[id], nil })
	h := mw(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	uid := uuid.New()
	call := func() int {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest("POST", "/", nil)
		h.ServeHTTP(rec, req.WithContext(WithClaims(req.Context(), Claims{UserID: uid})))
		return rec.Code
	}
	if c := call(); c != 403 {
		t.Fatalf("not onboarded: %d", c)
	}
	onboarded[uid] = true
	if c := call(); c != 200 {
		t.Fatalf("onboarded: %d", c)
	}
}
