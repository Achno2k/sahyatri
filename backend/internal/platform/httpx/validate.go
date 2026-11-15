package httpx

import (
	"bytes"
	"encoding/json"
	"net/http"
	"regexp"
	"strconv"
)

// Fields collects validation failures: v := httpx.Fields{}; v.Check(ok, "name", "required"); return v.Err().
type Fields map[string]string

// Check records msg for field when ok is false. The first failure per field wins.
func (f Fields) Check(ok bool, field, msg string) {
	if !ok {
		if _, seen := f[field]; !seen {
			f[field] = msg
		}
	}
}

// Err returns a 422 validation_error, or nil when nothing failed.
func (f Fields) Err() error {
	if len(f) == 0 {
		return nil
	}
	return &Error{Status: http.StatusUnprocessableEntity, Code: "validation_error", Message: "Some fields are invalid.", Fields: f}
}

// Invalid is a one-field validation error.
func Invalid(field, msg string) error { return Fields{field: msg}.Err() }

var e164 = regexp.MustCompile(`^\+[1-9][0-9]{6,14}$`)

// IsPhone reports whether s is an E.164 phone number.
func IsPhone(s string) bool { return e164.MatchString(s) }

// Opt is a PATCH field: Set is false when the key was absent, Null is true for an explicit null.
type Opt[T any] struct {
	Set  bool
	Null bool
	V    T
}

func (o *Opt[T]) UnmarshalJSON(b []byte) error {
	o.Set = true
	if bytes.Equal(b, []byte("null")) {
		o.Null = true
		return nil
	}
	return json.Unmarshal(b, &o.V)
}

// Ptr is the value as a pointer: nil when null or absent.
func (o Opt[T]) Ptr() *T {
	if !o.Set || o.Null {
		return nil
	}
	return &o.V
}

// QueryLimit reads ?limit= with a default and maximum.
func QueryLimit(r *http.Request, def, max int) (int, error) {
	s := r.URL.Query().Get("limit")
	if s == "" {
		return def, nil
	}
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 || n > max {
		return 0, Invalid("limit", "must be 1 to "+strconv.Itoa(max))
	}
	return n, nil
}
