package auth_test

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log/slog"
	"math/big"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/golang-jwt/jwt/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/auth"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
	"github.com/Achno2k/sahyatri/backend/internal/users"
	"github.com/Achno2k/sahyatri/backend/internal/vehicles"
)

const testAud = "test-client"

type env struct {
	t    *testing.T
	pool *pgxpool.Pool
	h    http.Handler
	key  *rsa.PrivateKey
}

func newEnv(t *testing.T) *env {
	pool := testdb.New(t)
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	jwks := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{"keys": []map[string]string{{
			"kid": "k1", "kty": "RSA",
			"n": base64.RawURLEncoding.EncodeToString(key.N.Bytes()),
			"e": base64.RawURLEncoding.EncodeToString(big.NewInt(int64(key.E)).Bytes()),
		}}})
	}))
	t.Cleanup(jwks.Close)
	verifier := &auth.JWKSVerifier{JWKSURL: jwks.URL, Issuers: []string{"https://accounts.google.com"}, Audiences: []string{testAud}}

	log := slog.New(slog.DiscardHandler)
	tokens := authn.NewTokens("test-secret-test-secret-test-secret!")
	photos := users.Photos{BaseURL: "https://cdn.test"}
	svc := auth.NewService(auth.NewRepo(pool), tokens, auth.Config{
		OtpHMACKey: "hmac-key-hmac-key-hmac-key-hmac-key", OtpDevMode: true, SMS: auth.LogSMS{Log: log},
		Photos: photos, Google: verifier, Apple: verifier,
	})
	r := chi.NewRouter()
	r.Route("/v1", func(v1 chi.Router) {
		v1.Group(func(authed chi.Router) {
			authed.Use(tokens.Middleware)
			auth.Mount(v1, authed, svc)
			users.Mount(authed, users.NewService(users.NewRepo(pool), photos, users.DevPresigner{Log: log}))
			vehicles.Mount(authed, vehicles.NewService(vehicles.NewRepo(pool)))
		})
	})
	return &env{t: t, pool: pool, h: r, key: key}
}

type resp struct {
	code int
	hdr  http.Header
	body map[string]any
}

func (e *env) do(method, path, token string, body any) resp {
	e.t.Helper()
	var buf bytes.Buffer
	if body != nil {
		_ = json.NewEncoder(&buf).Encode(body)
	}
	req := httptest.NewRequest(method, path, &buf)
	req.RemoteAddr = "192.0.2.10:5555"
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, req)
	out := resp{code: w.Code, hdr: w.Header()}
	if w.Body.Len() > 0 {
		if err := json.Unmarshal(w.Body.Bytes(), &out.body); err != nil {
			e.t.Fatalf("%s %s: bad json %q", method, path, w.Body.String())
		}
	}
	return out
}

func (e *env) want(r resp, code int, errCode string) {
	e.t.Helper()
	if r.code != code {
		e.t.Fatalf("status %d, want %d: %v", r.code, code, r.body)
	}
	if errCode != "" {
		if got := r.body["error"].(map[string]any)["code"]; got != errCode {
			e.t.Fatalf("error code %v, want %s", got, errCode)
		}
	}
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(context.Background(), sql, args...); err != nil {
		e.t.Fatal(err)
	}
}

// login signs in phone with the dev code and returns access and refresh tokens.
func (e *env) login(phone string) (string, string, map[string]any) {
	e.t.Helper()
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone}), 200, "")
	r := e.do("POST", "/v1/auth/otp/verify", "", map[string]string{"phone": phone, "code": "123456", "platform": "android"})
	e.want(r, 200, "")
	return r.body["access_token"].(string), r.body["refresh_token"].(string), r.body["user"].(map[string]any)
}

func TestOtpLoginAndOnboarding(t *testing.T) {
	e := newEnv(t)
	phone := "+919812345678"
	r := e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone})
	e.want(r, 200, "")
	if r.body["expires_in_s"] != 300.0 || r.body["resend_after_s"] != 30.0 {
		t.Fatalf("otp sent body %v", r.body)
	}
	r = e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone})
	e.want(r, 429, "rate_limited")
	if r.hdr.Get("Retry-After") == "" {
		t.Fatal("no Retry-After")
	}
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": "98123"}), 422, "validation_error")

	verify := map[string]string{"phone": phone, "code": "000000", "platform": "ios"}
	e.want(e.do("POST", "/v1/auth/otp/verify", "", verify), 400, "otp_invalid")
	verify["code"] = "123456"
	r = e.do("POST", "/v1/auth/otp/verify", "", verify)
	e.want(r, 200, "")
	for _, k := range []string{"access_token", "access_expires_at", "refresh_token", "refresh_expires_at"} {
		if r.body[k] == nil {
			t.Fatalf("missing %s", k)
		}
	}
	user := r.body["user"].(map[string]any)
	if user["phone"] != phone || user["phone_verified_at"] == nil || user["name"] != "" || user["onboarded_at"] != nil {
		t.Fatalf("new user %v", user)
	}
	access := r.body["access_token"].(string)
	// Consumed code cannot be reused.
	e.want(e.do("POST", "/v1/auth/otp/verify", "", verify), 400, "otp_expired")

	// Second login finds the same user.
	e.exec(`UPDATE otp_challenges SET created_at = created_at - interval '1 minute'`)
	_, _, again := e.login(phone)
	if again["id"] != user["id"] {
		t.Fatal("second login created another user")
	}

	e.want(e.do("GET", "/v1/me", "", nil), 401, "unauthorized")
	e.want(e.do("GET", "/v1/me", access, nil), 200, "")
	e.want(e.do("PATCH", "/v1/me", access, map[string]any{"phone": "+911111111111"}), 422, "validation_error")
	e.want(e.do("PATCH", "/v1/me", access, map[string]any{"name": nil}), 422, "validation_error")
	e.want(e.do("PATCH", "/v1/me", access, map[string]any{"gender": "x"}), 422, "validation_error")
	e.want(e.do("PATCH", "/v1/me", access, map[string]any{}), 422, "validation_error")
	e.want(e.do("PATCH", "/v1/me", access, map[string]any{"dob": "2999-01-01"}), 422, "validation_error")

	r = e.do("PATCH", "/v1/me", access, map[string]any{"name": "  Asha  ", "email": "a@b.co", "dob": "1990-02-03", "bio": "hi"})
	e.want(r, 200, "")
	if r.body["name"] != "Asha" || r.body["dob"] != "1990-02-03" || r.body["onboarded_at"] != nil {
		t.Fatalf("patched %v", r.body)
	}
	r = e.do("PATCH", "/v1/me", access, map[string]any{"gender": "female", "email": nil})
	e.want(r, 200, "")
	if r.body["onboarded_at"] == nil || r.body["email"] != nil || r.body["bio"] != "hi" {
		t.Fatalf("onboarding %v", r.body)
	}
	ok, err := users.OnboardedFunc(e.pool)(context.Background(), authn.User(httptest.NewRequest("GET", "/", nil)).UserID)
	if err != nil || ok {
		t.Fatalf("unknown user onboarded=%v err=%v", ok, err)
	}

	pub := e.do("GET", "/v1/users/"+user["id"].(string), access, nil)
	e.want(pub, 200, "")
	for _, k := range []string{"phone", "email", "dob"} {
		if _, has := pub.body[k]; has {
			t.Fatalf("public profile leaks %s", k)
		}
	}
	e.want(e.do("GET", "/v1/users/00000000-0000-7000-8000-000000000000", access, nil), 404, "not_found")
}

func TestOtpLimits(t *testing.T) {
	e := newEnv(t)
	phone := "+919800000001"
	// Five wrong attempts burn the code.
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone}), 200, "")
	bad := map[string]string{"phone": phone, "code": "111111", "platform": "ios"}
	for i := 0; i < 4; i++ {
		e.want(e.do("POST", "/v1/auth/otp/verify", "", bad), 400, "otp_invalid")
	}
	e.want(e.do("POST", "/v1/auth/otp/verify", "", bad), 400, "otp_expired")
	bad["code"] = "123456"
	e.want(e.do("POST", "/v1/auth/otp/verify", "", bad), 400, "otp_expired")

	// 5 sends per phone per hour (cooldown skipped by ageing rows).
	for i := 0; i < 4; i++ {
		e.exec(`UPDATE otp_challenges SET created_at = created_at - interval '31 seconds'`)
		e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone}), 200, "")
	}
	e.exec(`UPDATE otp_challenges SET created_at = created_at - interval '31 seconds'`)
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": phone}), 429, "rate_limited")

	// 20 sends per IP per hour.
	e.exec(`INSERT INTO otp_challenges (id, phone, purpose, code_hash, expires_at, request_ip, created_at)
		SELECT gen_random_uuid(), '+9170000000' || g, 'login', 'x', now(), '192.0.2.10', now() - interval '10 minutes'
		FROM generate_series(10, 24) g`)
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": "+919800000002"}), 429, "rate_limited")
	e.want(e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": "+919800000003"}), 429, "rate_limited")

	// Expired code.
	e.exec(`UPDATE otp_challenges SET expires_at = now() - interval '1 second'`)
	e.want(e.do("POST", "/v1/auth/otp/verify", "", bad), 400, "otp_expired")
}

func TestOtpIPLimitConcurrent(t *testing.T) {
	e := newEnv(t)
	e.exec(`INSERT INTO otp_challenges (id, phone, purpose, code_hash, expires_at, request_ip, created_at)
		SELECT gen_random_uuid(), '+9170000000' || g, 'login', 'x', now(), '192.0.2.10', now() - interval '10 minutes'
		FROM generate_series(10, 28) g`)
	// Slow inserts so both requests would read the count before either commits without the IP lock.
	e.exec(`CREATE FUNCTION slow_otp_insert() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN PERFORM pg_sleep(0.3); RETURN NEW; END $$`)
	e.exec(`CREATE TRIGGER slow_otp_insert BEFORE INSERT ON otp_challenges FOR EACH ROW EXECUTE FUNCTION slow_otp_insert()`)
	codes := make(chan int, 2)
	var wg sync.WaitGroup
	for i := range 2 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes <- e.do("POST", "/v1/auth/otp/send", "", map[string]string{"phone": fmt.Sprintf("+91985500000%d", i)}).code
		}()
	}
	wg.Wait()
	close(codes)
	ok := 0
	for c := range codes {
		if c == 200 {
			ok++
		}
	}
	if ok != 1 {
		t.Fatalf("19 prior IP sends: %d of 2 concurrent sends accepted, want 1", ok)
	}
}

func TestRefreshRotation(t *testing.T) {
	e := newEnv(t)
	_, r1, _ := e.login("+919800000010")

	refresh := func(tok string) resp {
		return e.do("POST", "/v1/auth/refresh", "", map[string]string{"refresh_token": tok})
	}
	a := refresh(r1)
	e.want(a, 200, "")
	r2 := a.body["refresh_token"].(string)
	if r2 == r1 || a.body["access_token"] == nil || a.body["refresh_expires_at"] == nil {
		t.Fatalf("rotation %v", a.body)
	}
	// Lost response: r1 is accepted once more within 60 s.
	b := refresh(r1)
	e.want(b, 200, "")
	r3 := b.body["refresh_token"].(string)
	e.want(refresh(r2), 200, "")
	// Second reuse of r1 revokes the session; every token of it is dead.
	e.want(refresh(r1), 401, "invalid_refresh_token")
	e.want(refresh(r3), 401, "invalid_refresh_token")
	e.want(refresh("nope"), 401, "invalid_refresh_token")
	e.want(e.do("POST", "/v1/auth/refresh", "", map[string]string{}), 422, "validation_error")

	// Reuse after 60 s revokes too, even with the retry unused.
	e.exec(`DELETE FROM otp_challenges`) // stay under the 5 sends per phone per hour
	_, s1, _ := e.login("+919800000010")
	e.want(refresh(s1), 200, "")
	e.exec(`UPDATE refresh_tokens SET consumed_at = now() - interval '61 seconds' WHERE consumed_at IS NOT NULL`)
	e.want(refresh(s1), 401, "invalid_refresh_token")

	// Logout revokes the session's refresh tokens; logout-all revokes every session.
	e.exec(`DELETE FROM otp_challenges`) // stay under the 5 sends per phone per hour
	acc, t1, _ := e.login("+919800000010")
	e.want(e.do("POST", "/v1/auth/logout", acc, nil), 204, "")
	e.want(refresh(t1), 401, "invalid_refresh_token")

	e.exec(`DELETE FROM otp_challenges`) // stay under the 5 sends per phone per hour
	acc, u1, _ := e.login("+919800000010")
	e.exec(`DELETE FROM otp_challenges`) // stay under the 5 sends per phone per hour
	_, u2, _ := e.login("+919800000010")
	e.want(e.do("POST", "/v1/auth/logout-all", acc, nil), 204, "")
	e.want(refresh(u1), 401, "invalid_refresh_token")
	e.want(refresh(u2), 401, "invalid_refresh_token")

	// Expired session.
	e.exec(`DELETE FROM otp_challenges`) // stay under the 5 sends per phone per hour
	_, v1, _ := e.login("+919800000010")
	e.exec(`UPDATE sessions SET expires_at = now() - interval '1 second'`)
	e.want(refresh(v1), 401, "invalid_refresh_token")
}

func TestVehicles(t *testing.T) {
	e := newEnv(t)
	a, _, _ := e.login("+919800000020")
	b, _, _ := e.login("+919800000021")

	e.want(e.do("POST", "/v1/vehicles", a, map[string]any{"make": "Maruti", "model": "Swift", "color": "White", "plate": "mh-12 ab 1234"}), 422, "validation_error")
	e.want(e.do("POST", "/v1/vehicles", a, map[string]any{"make": "", "model": "Swift", "color": "White", "plate": "MH12", "passenger_seats": 7}), 422, "validation_error")
	r := e.do("POST", "/v1/vehicles", a, map[string]any{"make": "Maruti", "model": "Swift", "color": "White", "plate": "mh-12 ab 1234", "passenger_seats": 4})
	e.want(r, 201, "")
	if r.body["plate"] != "MH12AB1234" {
		t.Fatalf("plate %v", r.body["plate"])
	}
	id := r.body["id"].(string)

	l := e.do("GET", "/v1/vehicles", a, nil)
	e.want(l, 200, "")
	if n := len(l.body["items"].([]any)); n != 1 {
		t.Fatalf("items %d", n)
	}
	l = e.do("GET", "/v1/vehicles", b, nil)
	if n := len(l.body["items"].([]any)); n != 0 {
		t.Fatalf("other user sees %d vehicles", n)
	}

	e.want(e.do("PATCH", "/v1/vehicles/"+id, b, map[string]any{"color": "Red"}), 404, "not_found")
	e.want(e.do("DELETE", "/v1/vehicles/"+id, b, nil), 404, "not_found")
	e.want(e.do("PATCH", "/v1/vehicles/"+id, a, map[string]any{"color": nil}), 422, "validation_error")
	e.want(e.do("PATCH", "/v1/vehicles/"+id, a, map[string]any{}), 422, "validation_error")
	r = e.do("PATCH", "/v1/vehicles/"+id, a, map[string]any{"color": "Red", "passenger_seats": 3})
	e.want(r, 200, "")
	if r.body["color"] != "Red" || r.body["passenger_seats"] != 3.0 || r.body["make"] != "Maruti" {
		t.Fatalf("patched %v", r.body)
	}
	e.want(e.do("DELETE", "/v1/vehicles/"+id, a, nil), 204, "")
	e.want(e.do("DELETE", "/v1/vehicles/"+id, a, nil), 404, "not_found")
	e.want(e.do("PATCH", "/v1/vehicles/"+id, a, map[string]any{"color": "Blue"}), 404, "not_found")
	l = e.do("GET", "/v1/vehicles", a, nil)
	if n := len(l.body["items"].([]any)); n != 0 {
		t.Fatalf("deleted vehicle listed")
	}
	e.want(e.do("PATCH", "/v1/vehicles/not-a-uuid", a, map[string]any{"color": "Blue"}), 404, "not_found")
}

func (e *env) idToken(sub, nonce, aud string, exp time.Time) string {
	e.t.Helper()
	sum := sha256.Sum256([]byte(nonce))
	tok := jwt.NewWithClaims(jwt.SigningMethodRS256, jwt.MapClaims{
		"iss": "https://accounts.google.com", "aud": aud, "sub": sub, "exp": exp.Unix(),
		"nonce": hex.EncodeToString(sum[:]), "name": "Ravi Kumar",
	})
	tok.Header["kid"] = "k1"
	s, err := tok.SignedString(e.key)
	if err != nil {
		e.t.Fatal(err)
	}
	return s
}

func TestSocialAndLinkPhone(t *testing.T) {
	e := newEnv(t)
	nonce := "0123456789abcdef-nonce"
	exp := time.Now().Add(time.Hour)
	body := func(tok string) map[string]string {
		return map[string]string{"id_token": tok, "nonce": nonce, "platform": "ios"}
	}
	e.want(e.do("POST", "/v1/auth/google", "", body(e.idToken("g1", nonce, "other-aud", exp))), 401, "invalid_id_token")
	e.want(e.do("POST", "/v1/auth/google", "", body(e.idToken("g1", "wrong-nonce-wrong-nonce", testAud, exp))), 401, "invalid_id_token")
	e.want(e.do("POST", "/v1/auth/google", "", body(e.idToken("g1", nonce, testAud, time.Now().Add(-time.Minute)))), 401, "invalid_id_token")
	e.want(e.do("POST", "/v1/auth/google", "", body("garbage")), 401, "invalid_id_token")

	r := e.do("POST", "/v1/auth/google", "", body(e.idToken("g1", nonce, testAud, exp)))
	e.want(r, 200, "")
	user := r.body["user"].(map[string]any)
	if user["name"] != "Ravi Kumar" || user["phone"] != nil {
		t.Fatalf("social user %v", user)
	}
	access := r.body["access_token"].(string)
	r = e.do("POST", "/v1/auth/google", "", body(e.idToken("g1", nonce, testAud, exp)))
	e.want(r, 200, "")
	if r.body["user"].(map[string]any)["id"] != user["id"] {
		t.Fatal("second social login created another user")
	}

	// Phone owned by someone else.
	e.login("+919800000030")
	e.want(e.do("POST", "/v1/me/phone/send", access, map[string]string{"phone": "+919800000030"}), 409, "phone_taken")

	phone := "+919800000031"
	e.want(e.do("POST", "/v1/me/phone/send", access, map[string]string{"phone": phone}), 200, "")
	// A login OTP verify does not accept a link_phone code.
	e.want(e.do("POST", "/v1/auth/otp/verify", "", map[string]string{"phone": phone, "code": "123456", "platform": "ios"}), 400, "otp_expired")
	e.want(e.do("POST", "/v1/me/phone/verify", access, map[string]string{"phone": phone, "code": "999999"}), 400, "otp_invalid")
	r = e.do("POST", "/v1/me/phone/verify", access, map[string]string{"phone": phone, "code": "123456"})
	e.want(r, 200, "")
	if r.body["phone"] != phone || r.body["phone_verified_at"] == nil {
		t.Fatalf("linked %v", r.body)
	}
	r = e.do("PATCH", "/v1/me", access, map[string]any{"gender": "male"})
	e.want(r, 200, "")
	if r.body["onboarded_at"] == nil {
		t.Fatal("social user with linked phone not onboarded")
	}
	// Phone login now reaches the social user.
	e.exec(`UPDATE otp_challenges SET created_at = created_at - interval '1 minute'`)
	_, _, u := e.login(phone)
	if u["id"] != user["id"] {
		t.Fatal("phone login after link found another user")
	}
}

func TestMeExtras(t *testing.T) {
	e := newEnv(t)
	a, _, me := e.login("+919800000040")
	b, _, other := e.login("+919800000041")

	r := e.do("POST", "/v1/me/photo-url", a, map[string]any{"content_type": "image/png", "size_bytes": 1000})
	e.want(r, 200, "")
	if r.body["method"] != "PUT" || r.body["upload_url"] == nil || r.body["expires_at"] == nil {
		t.Fatalf("photo upload %v", r.body)
	}
	if got := e.do("GET", "/v1/me", a, nil).body["photo_url"]; got != r.body["photo_url"] {
		t.Fatalf("photo_url %v vs %v", got, r.body["photo_url"])
	}
	e.want(e.do("POST", "/v1/me/photo-url", a, map[string]any{"content_type": "image/gif", "size_bytes": 1000}), 422, "validation_error")
	e.want(e.do("POST", "/v1/me/photo-url", a, map[string]any{"content_type": "image/png", "size_bytes": 5242881}), 422, "validation_error")

	e.want(e.do("PUT", "/v1/me/fcm-token", a, map[string]any{"fcm_token": "tok-1"}), 204, "")
	e.want(e.do("PUT", "/v1/me/fcm-token", b, map[string]any{"fcm_token": "tok-1"}), 204, "")
	var n int
	if err := e.pool.QueryRow(context.Background(), `SELECT count(*) FROM sessions WHERE fcm_token = 'tok-1'`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("fcm token on %d sessions (err %v)", n, err)
	}
	e.want(e.do("PUT", "/v1/me/fcm-token", a, map[string]any{"fcm_token": ""}), 422, "validation_error")

	// Ratings: only revealed, newest first, keyset pages.
	e.exec(`INSERT INTO users (id, name) VALUES ('00000000-0000-7000-8000-0000000000d1', 'Drv')`)
	e.exec(`INSERT INTO vehicles (id, owner_id, make, model, color, plate, passenger_seats)
		VALUES ('00000000-0000-7000-8000-0000000000a1', '00000000-0000-7000-8000-0000000000d1', 'M', 'S', 'W', 'MH12', 4)`)
	e.exec(`INSERT INTO rides (id, driver_id, vehicle_id, vehicle_make, vehicle_model, vehicle_color, vehicle_plate,
		origin_name, origin_point, dest_name, dest_point, depart_at, distance_m, duration_s, route_polyline,
		seats_total, seats_left, price_paise, fee_paise, booking_mode)
		VALUES ('00000000-0000-7000-8000-0000000000b1', '00000000-0000-7000-8000-0000000000d1', '00000000-0000-7000-8000-0000000000a1',
		'M','S','W','MH12','A', 'POINT(73 18)', 'B', 'POINT(72 19)', now(), 1000, 600, '', 4, 4, 100, 900, 'instant')`)
	for i, rater := range []string{me["id"].(string), other["id"].(string), me["id"].(string)} {
		e.exec(`INSERT INTO bookings (id, ride_id, passenger_id, seats, seat_price_paise, fee_total_paise, status, hold_expires_at, idempotency_key, request_hash)
			VALUES (gen_random_uuid(), '00000000-0000-7000-8000-0000000000b1', $1, 1, 100, 900, 'completed', now(), $2, 'h')`, rater, "k"+string(rune('0'+i)))
		revealed := "now()"
		if i == 2 {
			revealed = "NULL"
		}
		e.exec(`INSERT INTO ratings (id, booking_id, rater_id, ratee_id, stars, revealed_at, created_at)
			SELECT gen_random_uuid(), b.id, $1, '00000000-0000-7000-8000-0000000000d1', $2, `+revealed+`, now() - make_interval(mins => $3)
			FROM bookings b WHERE b.idempotency_key = $4`, rater, 5-i, i, "k"+string(rune('0'+i)))
	}
	p := e.do("GET", "/v1/users/00000000-0000-7000-8000-0000000000d1/ratings?limit=1", a, nil)
	e.want(p, 200, "")
	items := p.body["items"].([]any)
	if len(items) != 1 || items[0].(map[string]any)["stars"] != 5.0 || p.body["next_cursor"] == nil {
		t.Fatalf("page 1 %v", p.body)
	}
	p = e.do("GET", "/v1/users/00000000-0000-7000-8000-0000000000d1/ratings?limit=1&cursor="+p.body["next_cursor"].(string), a, nil)
	e.want(p, 200, "")
	items = p.body["items"].([]any)
	if len(items) != 1 || items[0].(map[string]any)["stars"] != 4.0 {
		t.Fatalf("page 2 %v", p.body)
	}
	if p.body["next_cursor"] != nil {
		t.Fatalf("unrevealed rating leaked: %v", p.body)
	}
	e.want(e.do("GET", "/v1/users/00000000-0000-7000-8000-0000000000d1/ratings?cursor=zz", a, nil), 422, "validation_error")
	e.want(e.do("GET", "/v1/users/00000000-0000-7000-8000-0000000000d1/ratings?limit=51", a, nil), 422, "validation_error")
	e.want(e.do("GET", "/v1/users/00000000-0000-7000-8000-0000000000e1/ratings", a, nil), 404, "not_found")
}
