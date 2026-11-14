// Package ratings lets both sides of a completed booking rate each other, hidden until both rated or 7 days pass.
package ratings

import (
	"net/http"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

const (
	// KindRevealRatings reveals a booking's ratings 7 days after the ride completed.
	KindRevealRatings = "reveal_ratings"
	rateWindow        = 7 * 24 * time.Hour
)

var (
	errAlreadyRated = httpx.E(http.StatusConflict, "already_rated", "You have already rated this trip.")
	errNotRateable  = httpx.E(http.StatusConflict, "not_rateable", "This trip cannot be rated.")
)

// SubmitRequest is POST /bookings/{id}/rating.
type SubmitRequest struct {
	Stars   int32   `json:"stars"`
	Comment *string `json:"comment"`
}

func (s *SubmitRequest) Validate() error {
	v := httpx.Fields{}
	v.Check(s.Stars >= 1 && s.Stars <= 5, "stars", "must be 1 to 5")
	v.Check(s.Comment == nil || utf8.RuneCountInString(*s.Comment) <= 1000, "comment", "must be at most 1000 characters")
	return v.Err()
}

type RatingSubmitted struct {
	ID        uuid.UUID `json:"id"`
	Stars     int32     `json:"stars"`
	Comment   *string   `json:"comment"`
	Revealed  bool      `json:"revealed"`
	CreatedAt time.Time `json:"created_at"`
}

type revealPayload struct {
	BookingID uuid.UUID `json:"booking_id"`
}
