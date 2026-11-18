package bookings

import (
	"net/http"
	"time"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

// RequestBody is POST /rides/{id}/bookings.
type RequestBody struct {
	Seats int `json:"seats"`
}

func (b RequestBody) Validate() error {
	v := httpx.Fields{}
	v.Check(b.Seats >= 1 && b.Seats <= 6, "seats", "must be 1 to 6")
	return v.Err()
}

// ReasonBody is the optional body of the cancel endpoints.
type ReasonBody struct {
	Reason *string `json:"reason"`
}

func (b ReasonBody) Validate() error {
	v := httpx.Fields{}
	v.Check(b.Reason == nil || len([]rune(*b.Reason)) <= 500, "reason", "must be at most 500 characters")
	return v.Err()
}

// VerifyBody is POST /bookings/{id}/payment/verify.
type VerifyBody struct {
	OrderID   string `json:"razorpay_order_id"`
	PaymentID string `json:"razorpay_payment_id"`
	Signature string `json:"razorpay_signature"`
}

func (b VerifyBody) Validate() error {
	v := httpx.Fields{}
	v.Check(b.OrderID != "", "razorpay_order_id", "required")
	v.Check(b.PaymentID != "", "razorpay_payment_id", "required")
	v.Check(b.Signature != "", "razorpay_signature", "required")
	return v.Err()
}

type Person struct {
	ID          uuid.UUID `json:"id"`
	Name        string    `json:"name"`
	PhotoURL    *string   `json:"photo_url"`
	RatingAvg   *float64  `json:"rating_avg"`
	RatingCount int32     `json:"rating_count"`
}

type PlacePoint struct {
	Name string  `json:"name"`
	Lat  float64 `json:"lat"`
	Lng  float64 `json:"lng"`
}

type Vehicle struct {
	Make  string  `json:"make"`
	Model string  `json:"model"`
	Color string  `json:"color"`
	Plate *string `json:"plate"`
}

type RideSummary struct {
	ID          uuid.UUID  `json:"id"`
	Driver      Person     `json:"driver"`
	Vehicle     Vehicle    `json:"vehicle"`
	Origin      PlacePoint `json:"origin"`
	Destination PlacePoint `json:"destination"`
	DepartAt    time.Time  `json:"depart_at"`
	ArriveAt    time.Time  `json:"arrive_at"`
	SeatsTotal  int32      `json:"seats_total"`
	SeatsLeft   int32      `json:"seats_left"`
	PricePaise  int32      `json:"price_paise"`
	FeePaise    int32      `json:"fee_paise"`
	Currency    string     `json:"currency"`
	BookingMode string     `json:"booking_mode"`
	Status      string     `json:"status"`
	TripPhase   string     `json:"trip_phase"`

	BookableUntil   time.Time `json:"bookable_until"`
	BookingOpen     bool      `json:"booking_open"`
	PendingRequests *int      `json:"pending_requests"` // always null here (driver ride cards only)
	ConfirmedSeats  *int      `json:"confirmed_seats"`  // always null here
}

type PaymentInfo struct {
	OrderID        uuid.UUID `json:"order_id"`
	GatewayOrderID *string   `json:"gateway_order_id"`
	AmountPaise    int32     `json:"amount_paise"`
	Currency       string    `json:"currency"`
	Status         string    `json:"status"`
	KeyID          *string   `json:"key_id"`
	DevMode        bool      `json:"dev_mode"`
}

type RefundInfo struct {
	AmountPaise int32  `json:"amount_paise"`
	Status      string `json:"status"`
	Reason      string `json:"reason"`
}

type Booking struct {
	ID                uuid.UUID           `json:"id"`
	Ride              RideSummary         `json:"ride"`
	Passenger         Person              `json:"passenger"`
	Seats             int32               `json:"seats"`
	SeatPricePaise    int32               `json:"seat_price_paise"`
	FeeTotalPaise     int32               `json:"fee_total_paise"`
	Currency          string              `json:"currency"`
	Status            string              `json:"status"`
	HoldExpiresAt     *time.Time          `json:"hold_expires_at"`
	ApprovalExpiresAt *time.Time          `json:"approval_expires_at"`
	CancelledBy       *string             `json:"cancelled_by"`
	CancelReason      *string             `json:"cancel_reason"`
	PaidAt            *time.Time          `json:"paid_at"`
	ConfirmedAt       *time.Time          `json:"confirmed_at"`
	ClosedAt          *time.Time          `json:"closed_at"`
	CreatedAt         time.Time           `json:"created_at"`
	Pickup            *rides.MeetingPoint `json:"pickup"`
	Drop              *rides.MeetingPoint `json:"drop"`
	Payment           *PaymentInfo        `json:"payment"`
	Refund            *RefundInfo         `json:"refund"`
	CanRate           bool                `json:"can_rate"`
	MyRating          *MyRating           `json:"my_rating"`
}

// MyRating is the caller's own rating on a booking, visible to them before reveal.
type MyRating struct {
	Stars   int32   `json:"stars"`
	Comment *string `json:"comment"`
}

type List struct {
	Items []Booking `json:"items"`
}

func conflict(code, msg string) *httpx.Error { return httpx.E(http.StatusConflict, code, msg) }

var (
	errInvalidState     = conflict("invalid_state", "This booking cannot do that now.")
	errSeatsUnavailable = conflict("seats_unavailable", "Not enough seats left.")
	errAlreadyBooked    = conflict("already_booked", "You already have a booking on this ride.")
	errOwnRide          = conflict("own_ride", "You cannot book your own ride.")
	errTooManyHolds     = conflict("too_many_holds", "Pay for or cancel an unpaid booking first.")
	errBookingClosed    = conflict("booking_closed", "This ride is no longer taking requests.")
	errDeadlinePassed   = conflict("deadline_passed", "The deadline for this has passed.")
	errIdempotency      = conflict("idempotency_conflict", "This Idempotency-Key was used for a different request.")
	errTooEarly         = conflict("too_early", "The trip can start from 30 minutes before departure.")
	errNoConfirmed      = conflict("no_confirmed_bookings", "Start needs at least one confirmed booking.")
	errPaymentInvalid   = httpx.E(http.StatusBadRequest, "payment_invalid", "Payment could not be verified.")
)
