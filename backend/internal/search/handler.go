package search

import (
	"net/http"
	"strconv"
	"time"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type handler struct{ s Service }

func (h handler) rides(r *http.Request) (httpx.Response, error) {
	qs := r.URL.Query()
	v := httpx.Fields{}
	q := Query{
		From:   places.QueryLatLng(r, v, "from_lat", "from_lng"),
		To:     places.QueryLatLng(r, v, "to_lat", "to_lng"),
		Seats:  1,
		Cursor: qs.Get("cursor"),
	}
	date, err := time.ParseInLocation(time.DateOnly, qs.Get("date"), IST)
	v.Check(err == nil, "date", "must be YYYY-MM-DD")
	q.Date = date
	if s := qs.Get("seats"); s != "" {
		n, err := strconv.Atoi(s)
		v.Check(err == nil && n >= 1 && n <= 6, "seats", "must be 1 to 6")
		q.Seats = n
	}
	limit, err := httpx.QueryLimit(r, 20, 50)
	if err != nil {
		return httpx.Response{}, err
	}
	q.Limit = limit
	if err := v.Err(); err != nil {
		return httpx.Response{}, err
	}
	page, err := h.s.Rides(r.Context(), authn.User(r).UserID, q)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(page), nil
}
