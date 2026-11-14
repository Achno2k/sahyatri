package search

import (
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

// Query is a parsed GET /search/rides request.
type Query struct {
	From, To places.LatLng
	Date     time.Time // midnight India time of the requested day
	Seats    int
	Cursor   string
	Limit    int
}

type Page struct {
	Items      []rides.Summary `json:"items"`
	NextCursor *string         `json:"next_cursor"`
}
