package httpx

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type body struct {
	Name  string      `json:"name"`
	Bio   Opt[string] `json:"bio"`
	Seats Opt[int]    `json:"seats"`
}

func (b body) Validate() error {
	v := Fields{}
	v.Check(b.Name != "", "name", "required")
	return v.Err()
}

func serve(h HandlerFunc, reqBody string) (*httptest.ResponseRecorder, map[string]map[string]any) {
	rec := httptest.NewRecorder()
	Handle(h).ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(reqBody)))
	var env map[string]map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &env)
	return rec, env
}

func decodeHandler(out *body) HandlerFunc {
	return func(r *http.Request) (Response, error) {
		if err := Decode(r, out); err != nil {
			return Response{}, err
		}
		return OK(map[string]string{"ok": "yes"}), nil
	}
}

func TestDecodeErrors(t *testing.T) {
	cases := []struct {
		name, body, code string
		status           int
		field            string
	}{
		{"empty", "", "invalid_json", 400, ""},
		{"malformed", "{", "invalid_json", 400, ""},
		{"two objects", `{"name":"a"}{}`, "invalid_json", 400, ""},
		{"trailing bracket", `{"name":"a"}]`, "invalid_json", 400, ""},
		{"trailing brace", `{"name":"a"}}`, "invalid_json", 400, ""},
		{"oversized suffix", `{"name":"a"}` + strings.Repeat(" ", maxBody) + `{}`, "payload_too_large", 413, ""},
		{"trailing whitespace ok", "{\"name\":\"a\"}\n  ", "", 200, ""},
		{"unknown field", `{"name":"a","phone":"x"}`, "validation_error", 422, "phone"},
		{"wrong type", `{"name":5}`, "validation_error", 422, "name"},
		{"validate", `{"name":""}`, "validation_error", 422, "name"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var b body
			rec, env := serve(decodeHandler(&b), c.body)
			if rec.Code != c.status || (c.code != "" && env["error"]["code"] != c.code) {
				t.Fatalf("got %d %v, want %d %s", rec.Code, env, c.status, c.code)
			}
			if c.field != "" {
				fields, _ := env["error"]["fields"].(map[string]any)
				if _, ok := fields[c.field]; !ok {
					t.Fatalf("fields %v missing %q", fields, c.field)
				}
			}
		})
	}
}

func TestOpt(t *testing.T) {
	var b body
	rec, _ := serve(decodeHandler(&b), `{"name":"a","bio":null}`)
	if rec.Code != 200 {
		t.Fatalf("status %d", rec.Code)
	}
	if !b.Bio.Set || !b.Bio.Null || b.Bio.Ptr() != nil {
		t.Fatalf("bio null: %+v", b.Bio)
	}
	if b.Seats.Set {
		t.Fatalf("absent seats marked set")
	}
	b = body{}
	serve(decodeHandler(&b), `{"name":"a","seats":3}`)
	if p := b.Seats.Ptr(); p == nil || *p != 3 {
		t.Fatalf("seats: %+v", b.Seats)
	}
}

func TestErrorEnvelope(t *testing.T) {
	rec, env := serve(func(*http.Request) (Response, error) {
		return Response{}, &Error{Status: 429, Code: "rate_limited", Message: "slow down", RetryAfter: 30}
	}, "")
	if rec.Code != 429 || env["error"]["code"] != "rate_limited" || rec.Header().Get("Retry-After") != "30" {
		t.Fatalf("got %d %v %v", rec.Code, env, rec.Header())
	}
	if _, has := env["error"]["fields"]; has {
		t.Fatalf("fields should be omitted: %v", env)
	}

	rec, env = serve(func(*http.Request) (Response, error) { return Response{}, errors.New("db down") }, "")
	if rec.Code != 500 || env["error"]["code"] != "internal" || strings.Contains(rec.Body.String(), "db down") {
		t.Fatalf("internal error leaked or wrong: %d %s", rec.Code, rec.Body.String())
	}
}

func TestNoContentAndRecoverer(t *testing.T) {
	rec, _ := serve(func(*http.Request) (Response, error) { return NoContent(), nil }, "")
	if rec.Code != 204 || rec.Body.Len() != 0 {
		t.Fatalf("got %d %q", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	Recoverer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") })).
		ServeHTTP(rec, httptest.NewRequest("GET", "/", nil))
	if rec.Code != 500 || !strings.Contains(rec.Body.String(), `"internal"`) {
		t.Fatalf("got %d %s", rec.Code, rec.Body.String())
	}
}
