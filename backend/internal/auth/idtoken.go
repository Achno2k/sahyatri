package auth

import (
	"context"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"slices"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// JWKSVerifier verifies RS256 ID tokens from Google or Apple against the provider's JWKS.
type JWKSVerifier struct {
	JWKSURL   string
	Issuers   []string
	Audiences []string // accepted client IDs; empty rejects every token
	Client    *http.Client

	mu        sync.Mutex
	keys      map[string]*rsa.PublicKey
	fetchedAt time.Time
}

func GoogleVerifier(clientIDs []string) *JWKSVerifier {
	return &JWKSVerifier{JWKSURL: "https://www.googleapis.com/oauth2/v3/certs",
		Issuers: []string{"https://accounts.google.com", "accounts.google.com"}, Audiences: clientIDs}
}

func AppleVerifier(clientIDs []string) *JWKSVerifier {
	return &JWKSVerifier{JWKSURL: "https://appleid.apple.com/auth/keys",
		Issuers: []string{"https://appleid.apple.com"}, Audiences: clientIDs}
}

type idClaims struct {
	Nonce string `json:"nonce"`
	Name  string `json:"name"`
	jwt.RegisteredClaims
}

// Verify checks signature, issuer, audience, expiry and nonce == sha256_hex(rawNonce).
func (v *JWKSVerifier) Verify(ctx context.Context, idToken, rawNonce string) (string, string, error) {
	if len(v.Audiences) == 0 {
		return "", "", errIDToken
	}
	var c idClaims
	_, err := jwt.ParseWithClaims(idToken, &c, func(t *jwt.Token) (any, error) {
		kid, _ := t.Header["kid"].(string)
		return v.key(ctx, kid)
	}, jwt.WithValidMethods([]string{"RS256"}), jwt.WithAudience(v.Audiences...), jwt.WithExpirationRequired())
	if err != nil {
		var kerr *keyFetchError
		if errors.As(err, &kerr) {
			return "", "", kerr.err // JWKS unreachable is our failure (500), not a bad token
		}
		return "", "", errIDToken
	}
	sum := sha256.Sum256([]byte(rawNonce))
	if !slices.Contains(v.Issuers, c.Issuer) || c.Subject == "" || c.Nonce != hex.EncodeToString(sum[:]) {
		return "", "", errIDToken
	}
	return c.Subject, c.Name, nil
}

type keyFetchError struct{ err error }

func (e *keyFetchError) Error() string { return e.err.Error() }

// key returns the key for kid, refetching the JWKS when it is over an hour old,
// or when kid is unknown (key rotation) and the last fetch is over a minute old.
func (v *JWKSVerifier) key(ctx context.Context, kid string) (*rsa.PublicKey, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	age := time.Since(v.fetchedAt)
	if k, ok := v.keys[kid]; ok && age < time.Hour {
		return k, nil
	}
	if v.keys == nil || age > time.Minute {
		keys, err := v.fetch(ctx)
		if err != nil {
			return nil, &keyFetchError{err}
		}
		v.keys, v.fetchedAt = keys, time.Now()
	}
	if k, ok := v.keys[kid]; ok {
		return k, nil
	}
	return nil, errors.New("unknown kid")
}

func (v *JWKSVerifier) fetch(ctx context.Context) (map[string]*rsa.PublicKey, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, v.JWKSURL, nil)
	if err != nil {
		return nil, err
	}
	client := v.Client
	if client == nil {
		client = http.DefaultClient
	}
	res, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("jwks fetch: %w", err)
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("jwks fetch: status %d", res.StatusCode)
	}
	var set struct {
		Keys []struct{ Kid, Kty, N, E string }
	}
	if err := json.NewDecoder(res.Body).Decode(&set); err != nil {
		return nil, fmt.Errorf("jwks decode: %w", err)
	}
	keys := map[string]*rsa.PublicKey{}
	for _, k := range set.Keys {
		n, err1 := base64.RawURLEncoding.DecodeString(k.N)
		e, err2 := base64.RawURLEncoding.DecodeString(k.E)
		if k.Kty != "RSA" || err1 != nil || err2 != nil {
			continue
		}
		keys[k.Kid] = &rsa.PublicKey{N: new(big.Int).SetBytes(n), E: int(new(big.Int).SetBytes(e).Int64())}
	}
	return keys, nil
}
