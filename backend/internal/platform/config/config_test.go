package config

import "testing"

func TestSwitches(t *testing.T) {
	t.Setenv("DATABASE_URL", "postgres://x")
	t.Setenv("JWT_SECRET", "0123456789abcdef0123456789abcdef")
	t.Setenv("OTP_HMAC_KEY", "0123456789abcdef0123456789abcdef")
	for _, c := range []struct {
		fee, dev, key    string
		wantFee, wantDev bool
	}{
		{"", "", "", false, true},
		{"TRUE", "", "k", false, false}, // only "true" turns the fee on; a key without the flag means Google
		{"true", "true", "k", true, true},
		{"1", "false", "k", false, false},
	} {
		t.Setenv("BOOKING_FEE_ENABLED", c.fee)
		t.Setenv("PLACES_DEV_MODE", c.dev)
		t.Setenv("GOOGLE_MAPS_API_KEY", c.key)
		cfg, err := Load()
		if err != nil {
			t.Fatal(err)
		}
		if cfg.BookingFeeEnabled != c.wantFee || cfg.PlacesDevMode != c.wantDev {
			t.Errorf("%+v: fee %v dev %v", c, cfg.BookingFeeEnabled, cfg.PlacesDevMode)
		}
	}
	// Google without a key fails at startup instead of 502 on every call.
	t.Setenv("PLACES_DEV_MODE", "false")
	t.Setenv("GOOGLE_MAPS_API_KEY", "")
	if _, err := Load(); err == nil {
		t.Fatal("PLACES_DEV_MODE=false without a key must fail")
	}
}
