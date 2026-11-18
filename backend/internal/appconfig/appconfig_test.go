package appconfig

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
)

func TestGetConfig(t *testing.T) {
	for _, on := range []bool{false, true} {
		r := chi.NewRouter()
		Mount(r, Config{BookingFeeEnabled: on})
		w := httptest.NewRecorder()
		r.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/config", nil)) // no Authorization header
		want := `{"booking_fee_enabled":false}`
		if on {
			want = `{"booking_fee_enabled":true}`
		}
		if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != want {
			t.Fatalf("fee %v: %d %s", on, w.Code, w.Body.String())
		}
	}
}
