// Package vehicles lets a user manage their own vehicles. Other users' vehicles are 404.
package vehicles

import (
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type Vehicle struct {
	ID             uuid.UUID `json:"id"`
	Make           string    `json:"make"`
	Model          string    `json:"model"`
	Color          string    `json:"color"`
	Plate          string    `json:"plate"`
	PassengerSeats int32     `json:"passenger_seats"`
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`
}

func toVehicle(v dbq.Vehicle) Vehicle {
	return Vehicle{ID: v.ID, Make: v.Make, Model: v.Model, Color: v.Color, Plate: v.Plate,
		PassengerSeats: v.PassengerSeats, CreatedAt: v.CreatedAt.UTC(), UpdatedAt: v.UpdatedAt.UTC()}
}

type List struct {
	Items []Vehicle `json:"items"`
}

// Create is POST /vehicles.
type Create struct {
	Make           string `json:"make"`
	Model          string `json:"model"`
	Color          string `json:"color"`
	Plate          string `json:"plate"`
	PassengerSeats *int32 `json:"passenger_seats"`
}

func (c *Create) Validate() error {
	v := httpx.Fields{}
	text(v, "make", &c.Make, 40)
	text(v, "model", &c.Model, 40)
	text(v, "color", &c.Color, 30)
	plate(v, &c.Plate)
	v.Check(c.PassengerSeats != nil, "passenger_seats", "required")
	v.Check(c.PassengerSeats == nil || seatsOK(*c.PassengerSeats), "passenger_seats", "must be 1 to 6")
	return v.Err()
}

// Patch is PATCH /vehicles/{id}. Omitted fields stay unchanged; null is rejected.
type Patch struct {
	Make           httpx.Opt[string] `json:"make"`
	Model          httpx.Opt[string] `json:"model"`
	Color          httpx.Opt[string] `json:"color"`
	Plate          httpx.Opt[string] `json:"plate"`
	PassengerSeats httpx.Opt[int32]  `json:"passenger_seats"`
}

func (p *Patch) Validate() error {
	v := httpx.Fields{}
	n := 0
	for _, f := range []struct {
		name string
		o    *httpx.Opt[string]
		max  int
	}{{"make", &p.Make, 40}, {"model", &p.Model, 40}, {"color", &p.Color, 30}, {"plate", &p.Plate, 0}} {
		if !f.o.Set {
			continue
		}
		n++
		v.Check(!f.o.Null, f.name, "cannot be null")
		if f.max == 0 {
			plate(v, &f.o.V)
		} else {
			text(v, f.name, &f.o.V, f.max)
		}
	}
	if p.PassengerSeats.Set {
		n++
		v.Check(!p.PassengerSeats.Null && seatsOK(p.PassengerSeats.V), "passenger_seats", "must be 1 to 6")
	}
	v.Check(n > 0, "body", "send at least one field")
	return v.Err()
}

func seatsOK(n int32) bool { return n >= 1 && n <= 6 }

func text(v httpx.Fields, field string, s *string, max int) {
	*s = strings.TrimSpace(*s)
	n := utf8.RuneCountInString(*s)
	v.Check(n >= 1 && n <= max, field, "must be 1 to "+strconv.Itoa(max)+" characters")
}

var plateRe = regexp.MustCompile(`^[A-Z0-9]{4,15}$`)

// plate normalizes in place: uppercased, spaces and dashes removed.
func plate(v httpx.Fields, s *string) {
	*s = strings.NewReplacer(" ", "", "-", "").Replace(strings.ToUpper(strings.TrimSpace(*s)))
	v.Check(plateRe.MatchString(*s), "plate", "must be 4 to 15 letters or digits")
}
