// Package users serves the caller's own profile, public profiles, photo upload URLs,
// the session's FCM token and received ratings.
package users

import (
	"net/http"
	"net/mail"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

// Me is the caller's own profile.
type Me struct {
	ID              uuid.UUID  `json:"id"`
	Phone           *string    `json:"phone"`
	PhoneVerifiedAt *time.Time `json:"phone_verified_at"`
	Name            string     `json:"name"`
	Gender          *string    `json:"gender"`
	Email           *string    `json:"email"`
	Dob             *string    `json:"dob"`
	Bio             *string    `json:"bio"`
	PhotoURL        *string    `json:"photo_url"`
	OnboardedAt     *time.Time `json:"onboarded_at"`
	RatingAvg       *float64   `json:"rating_avg"`
	RatingCount     int32      `json:"rating_count"`
	CreatedAt       time.Time  `json:"created_at"`
}

// PublicUser never includes phone, dob, email or sessions.
type PublicUser struct {
	ID          uuid.UUID `json:"id"`
	Name        string    `json:"name"`
	Gender      *string   `json:"gender"`
	Bio         *string   `json:"bio"`
	PhotoURL    *string   `json:"photo_url"`
	RatingAvg   *float64  `json:"rating_avg"`
	RatingCount int32     `json:"rating_count"`
	CreatedAt   time.Time `json:"created_at"`
}

// Photos turns stored photo keys into public URLs.
type Photos struct{ BaseURL string }

func (p Photos) URL(key *string) *string {
	if key == nil {
		return nil
	}
	u := p.BaseURL + "/" + *key
	return &u
}

func gender(g dbq.NullGender) *string {
	if !g.Valid {
		return nil
	}
	s := string(g.Gender)
	return &s
}

func utc(t *time.Time) *time.Time {
	if t == nil {
		return nil
	}
	u := t.UTC()
	return &u
}

// ToMe maps a user row to the Me response.
func (p Photos) ToMe(u dbq.User) Me {
	var dob *string
	if u.Dob != nil {
		s := u.Dob.Format(time.DateOnly)
		dob = &s
	}
	return Me{
		ID: u.ID, Phone: u.Phone, PhoneVerifiedAt: utc(u.PhoneVerifiedAt), Name: u.Name, Gender: gender(u.Gender),
		Email: u.Email, Dob: dob, Bio: u.Bio, PhotoURL: p.URL(u.PhotoKey), OnboardedAt: utc(u.OnboardedAt),
		RatingAvg: u.RatingAvg, RatingCount: u.RatingCount, CreatedAt: u.CreatedAt.UTC(),
	}
}

func (p Photos) toPublic(u dbq.User) PublicUser {
	return PublicUser{
		ID: u.ID, Name: u.Name, Gender: gender(u.Gender), Bio: u.Bio, PhotoURL: p.URL(u.PhotoKey),
		RatingAvg: u.RatingAvg, RatingCount: u.RatingCount, CreatedAt: u.CreatedAt.UTC(),
	}
}

// MePatch is PATCH /me. Only these fields are accepted (Decode rejects others).
type MePatch struct {
	Name   httpx.Opt[string] `json:"name"`
	Gender httpx.Opt[string] `json:"gender"`
	Email  httpx.Opt[string] `json:"email"`
	Dob    httpx.Opt[string] `json:"dob"`
	Bio    httpx.Opt[string] `json:"bio"`

	dob *time.Time // parsed Dob, set by Validate
}

func (p *MePatch) Validate() error {
	if !p.Name.Set && !p.Gender.Set && !p.Email.Set && !p.Dob.Set && !p.Bio.Set {
		return httpx.E(http.StatusUnprocessableEntity, "validation_error", "Send at least one field.")
	}
	v := httpx.Fields{}
	if p.Name.Set {
		p.Name.V = strings.TrimSpace(p.Name.V)
		n := utf8.RuneCountInString(p.Name.V)
		v.Check(!p.Name.Null, "name", "cannot be cleared")
		v.Check(n >= 1 && n <= 60, "name", "must be 1 to 60 characters")
	}
	if p.Gender.Set {
		v.Check(!p.Gender.Null, "gender", "cannot be cleared")
		g := dbq.Gender(p.Gender.V)
		v.Check(g == dbq.GenderMale || g == dbq.GenderFemale || g == dbq.GenderOther, "gender", "must be male, female or other")
	}
	if p.Email.Set && !p.Email.Null {
		p.Email.V = strings.TrimSpace(p.Email.V)
		a, err := mail.ParseAddress(p.Email.V)
		v.Check(err == nil && a.Address == p.Email.V && len(p.Email.V) <= 254, "email", "must be a valid email")
	}
	if p.Dob.Set && !p.Dob.Null {
		d, err := time.Parse(time.DateOnly, p.Dob.V)
		v.Check(err == nil, "dob", "must be a date like 1990-01-31")
		v.Check(err != nil || d.Before(time.Now().UTC().Truncate(24*time.Hour)), "dob", "must be in the past")
		p.dob = &d
	}
	if p.Bio.Set && !p.Bio.Null {
		v.Check(utf8.RuneCountInString(p.Bio.V) <= 500, "bio", "must be at most 500 characters")
	}
	return v.Err()
}

// PhotoURLRequest is POST /me/photo-url.
type PhotoURLRequest struct {
	ContentType string `json:"content_type"`
	SizeBytes   int64  `json:"size_bytes"`
}

const maxPhotoBytes = 5 << 20

var photoExt = map[string]string{"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp"}

func (p *PhotoURLRequest) Validate() error {
	v := httpx.Fields{}
	_, ok := photoExt[p.ContentType]
	v.Check(ok, "content_type", "must be image/jpeg, image/png or image/webp")
	v.Check(p.SizeBytes >= 1 && p.SizeBytes <= maxPhotoBytes, "size_bytes", "must be 1 to 5242880")
	return v.Err()
}

// PhotoUpload is the presigned upload the app performs.
type PhotoUpload struct {
	UploadURL string            `json:"upload_url"`
	Method    string            `json:"method"`
	Headers   map[string]string `json:"headers"`
	PhotoURL  string            `json:"photo_url"`
	ExpiresAt time.Time         `json:"expires_at"`
}

// FcmTokenRequest is PUT /me/fcm-token.
type FcmTokenRequest struct {
	FcmToken string `json:"fcm_token"`
}

func (f *FcmTokenRequest) Validate() error {
	if len(f.FcmToken) < 1 || len(f.FcmToken) > 4096 {
		return httpx.Invalid("fcm_token", "must be 1 to 4096 characters")
	}
	return nil
}

// UserSummary is a minimal user reference.
type UserSummary struct {
	ID       uuid.UUID `json:"id"`
	Name     string    `json:"name"`
	PhotoURL *string   `json:"photo_url"`
}

// RatingReceived is one revealed rating.
type RatingReceived struct {
	ID        uuid.UUID   `json:"id"`
	Stars     int32       `json:"stars"`
	Comment   *string     `json:"comment"`
	Rater     UserSummary `json:"rater"`
	CreatedAt time.Time   `json:"created_at"`
}

// RatingsPage is a keyset page of ratings.
type RatingsPage struct {
	Items      []RatingReceived `json:"items"`
	NextCursor *string          `json:"next_cursor"`
}
