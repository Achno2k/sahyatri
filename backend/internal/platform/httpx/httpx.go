// Package httpx is the only place that decodes requests, encodes responses and writes errors.
// Handlers have the signature HandlerFunc and never touch the http.ResponseWriter.
package httpx

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"runtime/debug"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/logger"
)

const maxBody = 1 << 20

// Error is an API error. It is written as {"error":{"code","message","fields"}}.
type Error struct {
	Status     int
	Code       string
	Message    string
	Fields     map[string]string
	RetryAfter int // seconds; sets the Retry-After header when > 0
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

// E builds an Error.
func E(status int, code, message string) *Error {
	return &Error{Status: status, Code: code, Message: message}
}

// Common errors. Return them as is; never mutate them.
var (
	ErrUnauthorized       = E(http.StatusUnauthorized, "unauthorized", "Sign in again.")
	ErrForbidden          = E(http.StatusForbidden, "forbidden", "You cannot do this.")
	ErrNotFound           = E(http.StatusNotFound, "not_found", "Not found.")
	ErrOnboardingRequired = E(http.StatusForbidden, "onboarding_required", "Finish your profile first.")
	ErrMethodNotAllowed   = E(http.StatusMethodNotAllowed, "method_not_allowed", "Method not allowed.")
	ErrInternal           = E(http.StatusInternalServerError, "internal", "Something went wrong. Try again.")
)

// Response is what a handler returns on success.
type Response struct {
	Status int
	Body   any // nil writes no body
}

func OK(body any) Response      { return Response{Status: http.StatusOK, Body: body} }
func Created(body any) Response { return Response{Status: http.StatusCreated, Body: body} }
func NoContent() Response       { return Response{Status: http.StatusNoContent} }

// HandlerFunc is the handler signature for every endpoint.
type HandlerFunc func(r *http.Request) (Response, error)

// Handle adapts a HandlerFunc to net/http.
func Handle(h HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		res, err := h(r)
		if err != nil {
			WriteError(w, r, err)
			return
		}
		writeJSON(w, r, res.Status, res.Body)
	}
}

// WriteError writes err as the error envelope. Non-API errors become 500 and are logged.
func WriteError(w http.ResponseWriter, r *http.Request, err error) {
	var e *Error
	if !errors.As(err, &e) {
		logger.From(r.Context()).Error("request failed", slog.String("err", err.Error()))
		e = ErrInternal
	}
	if e.RetryAfter > 0 {
		w.Header().Set("Retry-After", strconv.Itoa(e.RetryAfter))
	}
	type body struct {
		Code    string            `json:"code"`
		Message string            `json:"message"`
		Fields  map[string]string `json:"fields,omitempty"`
	}
	writeJSON(w, r, e.Status, map[string]body{"error": {e.Code, e.Message, e.Fields}})
}

func writeJSON(w http.ResponseWriter, r *http.Request, status int, v any) {
	if v == nil {
		w.WriteHeader(status)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		logger.From(r.Context()).Error("encode response", slog.String("err", err.Error()))
	}
}

// NotFound and MethodNotAllowed are for the router.
func NotFound(w http.ResponseWriter, r *http.Request) { WriteError(w, r, ErrNotFound) }
func MethodNotAllowed(w http.ResponseWriter, r *http.Request) {
	WriteError(w, r, ErrMethodNotAllowed)
}

// Validatable bodies are checked by Decode after parsing.
type Validatable interface{ Validate() error }

// Decode reads a JSON body into dst (unknown fields rejected, 1 MB max) and runs dst.Validate if present.
func Decode(r *http.Request, dst any) error {
	b, err := io.ReadAll(io.LimitReader(r.Body, maxBody+1))
	if err != nil {
		return E(http.StatusBadRequest, "invalid_json", "Could not read the request body.")
	}
	if len(b) > maxBody {
		return E(http.StatusRequestEntityTooLarge, "payload_too_large", "Request body is too large.")
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return decodeError(err)
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return E(http.StatusBadRequest, "invalid_json", "Body must be a single JSON object.")
	}
	if v, ok := dst.(Validatable); ok {
		return v.Validate()
	}
	return nil
}

func decodeError(err error) error {
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) && typeErr.Field != "" {
		return &Error{Status: http.StatusUnprocessableEntity, Code: "validation_error", Message: "Some fields are invalid.",
			Fields: map[string]string{typeErr.Field: "wrong type"}}
	}
	var apiErr *Error // from a custom UnmarshalJSON, e.g. Opt rejecting null
	if errors.As(err, &apiErr) {
		return apiErr
	}
	// encoding/json has no typed error for unknown fields; the message format is stable.
	if field, ok := strings.CutPrefix(err.Error(), "json: unknown field "); ok {
		return &Error{Status: http.StatusUnprocessableEntity, Code: "validation_error", Message: "Some fields are not allowed.",
			Fields: map[string]string{strings.Trim(field, `"`): "not allowed"}}
	}
	if errors.Is(err, io.EOF) {
		return E(http.StatusBadRequest, "invalid_json", "Request body is empty.")
	}
	return E(http.StatusBadRequest, "invalid_json", "Request body is not valid JSON.")
}

// PathUUID parses a UUID path parameter. A malformed ID is a 404.
func PathUUID(r *http.Request, name string) (uuid.UUID, error) {
	id, err := uuid.Parse(chi.URLParam(r, name))
	if err != nil {
		return uuid.Nil, ErrNotFound
	}
	return id, nil
}

// Recoverer turns a handler panic into a logged 500 with the error envelope.
func Recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if p := recover(); p != nil {
				if p == http.ErrAbortHandler {
					panic(p)
				}
				logger.From(r.Context()).Error("panic", slog.Any("panic", p), slog.String("stack", string(debug.Stack())))
				WriteError(w, r, ErrInternal)
			}
		}()
		next.ServeHTTP(w, r)
	})
}
