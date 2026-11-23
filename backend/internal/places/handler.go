package places

import (
	"net/http"
	"strconv"
	"unicode/utf8"

	"github.com/Achno2k/sahyatri/backend/internal/platform/authn"
	"github.com/Achno2k/sahyatri/backend/internal/platform/httpx"
)

type handler struct{ s Service }

func (h handler) autocomplete(r *http.Request) (httpx.Response, error) {
	q := r.URL.Query().Get("q")
	if n := utf8.RuneCountInString(q); n < 2 || n > 100 {
		return httpx.Response{}, httpx.Invalid("q", "must be 2 to 100 characters")
	}
	items, err := h.s.Autocomplete(r.Context(), q)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(placesResponse{Items: items}), nil
}

func (h handler) route(r *http.Request) (httpx.Response, error) {
	v := httpx.Fields{}
	from := QueryLatLng(r, v, "from_lat", "from_lng")
	to := QueryLatLng(r, v, "to_lat", "to_lng")
	if err := v.Err(); err != nil {
		return httpx.Response{}, err
	}
	route, err := h.s.Route(r.Context(), from, to)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(route), nil
}

func (h handler) nearby(r *http.Request) (httpx.Response, error) {
	v := httpx.Fields{}
	at := QueryLatLng(r, v, "lat", "lng")
	radius := defaultRadiusM
	if s := r.URL.Query().Get("radius_m"); s != "" {
		n, err := strconv.Atoi(s)
		v.Check(err == nil && n >= 200 && n <= 10_000, "radius_m", "must be 200 to 10000")
		radius = n
	}
	if err := v.Err(); err != nil {
		return httpx.Response{}, err
	}
	items, err := h.s.Nearby(r.Context(), at, radius)
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(nearbyResponse{Items: items}), nil
}

const defaultRadiusM = 3000

func (h handler) routeOptions(r *http.Request) (httpx.Response, error) {
	var in RouteRequest
	if err := httpx.Decode(r, &in); err != nil {
		return httpx.Response{}, err
	}
	items, err := h.s.RouteOptions(r.Context(), authn.User(r).UserID, in.From.point(), in.To.point())
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(routeOptionsResponse{Items: items}), nil
}

// QueryLatLng reads a required lat/lng pair from the query string, recording failures in v.
func QueryLatLng(r *http.Request, v httpx.Fields, latKey, lngKey string) LatLng {
	lat, err := strconv.ParseFloat(r.URL.Query().Get(latKey), 64)
	v.Check(err == nil && lat >= -90 && lat <= 90, latKey, "must be a number from -90 to 90")
	lng, err := strconv.ParseFloat(r.URL.Query().Get(lngKey), 64)
	v.Check(err == nil && lng >= -180 && lng <= 180, lngKey, "must be a number from -180 to 180")
	return LatLng{Lat: lat, Lng: lng}
}
