package places

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"math"
	"net/http"
	"time"
)

// Google is the real provider: Places API (New) and Routes API, server key in a header (never logged).
type Google struct {
	key       string
	placesURL string // https://places.googleapis.com/v1
	routesURL string // https://routes.googleapis.com/directions/v2:computeRoutes
	client    *http.Client
	log       *slog.Logger
}

// googleTimeout bounds every provider call; a timeout is a 502 places_unavailable.
const googleTimeout = 5 * time.Second

// NewGoogle returns the Google provider for key.
func NewGoogle(key string, log *slog.Logger) *Google {
	return &Google{
		key:       key,
		placesURL: "https://places.googleapis.com/v1",
		routesURL: "https://routes.googleapis.com/directions/v2:computeRoutes",
		client:    &http.Client{Timeout: googleTimeout},
		log:       log,
	}
}

// nearbyTypes are the Places (New) types searched for meeting spots.
var nearbyTypes = []string{"gas_station", "subway_station", "train_station", "transit_station", "bus_station"}

type gLatLng struct {
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
}

type gPlace struct {
	ID          string `json:"id"`
	DisplayName struct {
		Text string `json:"text"`
	} `json:"displayName"`
	ShortFormattedAddress string   `json:"shortFormattedAddress"`
	FormattedAddress      string   `json:"formattedAddress"`
	Location              gLatLng  `json:"location"`
	PrimaryType           string   `json:"primaryType"`
	Types                 []string `json:"types"`
}

func (g *Google) Nearby(ctx context.Context, at LatLng, radiusM int) ([]NearbyPlace, error) {
	body := map[string]any{
		"includedTypes":  nearbyTypes,
		"maxResultCount": maxNearby,
		"rankPreference": "DISTANCE",
		"languageCode":   "en",
		"locationRestriction": map[string]any{
			"circle": map[string]any{"center": gLatLng{at.Lat, at.Lng}, "radius": float64(radiusM)},
		},
	}
	var resp struct {
		Places []gPlace `json:"places"`
	}
	mask := "places.id,places.displayName,places.shortFormattedAddress,places.location,places.primaryType,places.types"
	if err := g.post(ctx, g.placesURL+"/places:searchNearby", mask, body, &resp); err != nil {
		return nil, err
	}
	out := make([]NearbyPlace, 0, len(resp.Places))
	for _, p := range resp.Places {
		pt := LatLng{p.Location.Latitude, p.Location.Longitude}
		out = append(out, NearbyPlace{
			PlaceID: p.ID, Name: p.DisplayName.Text, Address: p.ShortFormattedAddress, Kind: kindOf(p),
			Lat: pt.Lat, Lng: pt.Lng, DistanceM: int(math.Round(DistanceM(at, pt))),
		})
	}
	return out, nil
}

// kindOf maps Places types to NearbyPlace.kind, primary type first.
func kindOf(p gPlace) string {
	kinds := map[string]string{
		"gas_station": KindPetrolPump, "subway_station": KindMetroStation,
		"train_station": KindRailwayStation, "bus_station": KindBusStand,
	}
	if k, ok := kinds[p.PrimaryType]; ok {
		return k
	}
	for _, t := range p.Types {
		if k, ok := kinds[t]; ok {
			return k
		}
	}
	return KindOther
}

// Autocomplete uses Text Search (New), which returns the location in one call (no details lookup).
func (g *Google) Autocomplete(ctx context.Context, q string) ([]Place, error) {
	body := map[string]any{"textQuery": q, "regionCode": "IN", "languageCode": "en", "pageSize": maxSuggestions}
	var resp struct {
		Places []gPlace `json:"places"`
	}
	if err := g.post(ctx, g.placesURL+"/places:searchText", "places.displayName,places.formattedAddress,places.location", body, &resp); err != nil {
		return nil, err
	}
	out := make([]Place, 0, len(resp.Places))
	for _, p := range resp.Places {
		out = append(out, Place{Name: p.DisplayName.Text, Description: p.FormattedAddress,
			Lat: p.Location.Latitude, Lng: p.Location.Longitude})
	}
	return out, nil
}

func (g *Google) Routes(ctx context.Context, from, to LatLng) ([]RouteAlt, error) {
	wp := func(p LatLng) map[string]any {
		return map[string]any{"location": map[string]any{"latLng": gLatLng{p.Lat, p.Lng}}}
	}
	body := map[string]any{
		"origin": wp(from), "destination": wp(to),
		"travelMode": "DRIVE", "routingPreference": "TRAFFIC_AWARE",
		"computeAlternativeRoutes": true, "extraComputations": []string{"TOLLS"},
		"languageCode": "en-IN", "units": "METRIC",
	}
	var resp struct {
		Routes []struct {
			DistanceMeters int    `json:"distanceMeters"`
			Duration       string `json:"duration"`
			Description    string `json:"description"`
			Polyline       struct {
				EncodedPolyline string `json:"encodedPolyline"`
			} `json:"polyline"`
			TravelAdvisory struct {
				TollInfo *json.RawMessage `json:"tollInfo"`
			} `json:"travelAdvisory"`
		} `json:"routes"`
	}
	mask := "routes.distanceMeters,routes.duration,routes.description,routes.polyline.encodedPolyline,routes.travelAdvisory.tollInfo"
	if err := g.post(ctx, g.routesURL, mask, body, &resp); err != nil {
		return nil, err
	}
	if len(resp.Routes) == 0 {
		return nil, ErrUnavailable // no drivable route
	}
	out := make([]RouteAlt, 0, len(resp.Routes))
	for i, r := range resp.Routes {
		d, err := time.ParseDuration(r.Duration)
		if err != nil || r.Polyline.EncodedPolyline == "" {
			g.log.Warn("places: bad route in Routes API response", slog.Int("index", i))
			return nil, ErrUnavailable
		}
		summary := fmt.Sprintf("Route %d", i+1)
		if r.Description != "" {
			summary = "via " + r.Description
		}
		// With TOLLS requested, a missing tollInfo means no tolls are expected on the route.
		tolls := r.TravelAdvisory.TollInfo != nil
		out = append(out, RouteAlt{DistanceM: r.DistanceMeters, DurationS: int(d.Seconds()), Summary: summary,
			HasTolls: &tolls, Polyline: r.Polyline.EncodedPolyline})
	}
	return out, nil
}

// Route is the phase 1 single route: the recommended alternative.
func (g *Google) Route(ctx context.Context, from, to LatLng) (Route, error) {
	alts, err := g.Routes(ctx, from, to)
	if err != nil {
		return Route{}, err
	}
	return Route{DistanceM: alts[0].DistanceM, DurationS: alts[0].DurationS, Polyline: alts[0].Polyline}, nil
}

// post sends a JSON request with the key and field mask. Any failure is ErrUnavailable; the key is never logged.
func (g *Google) post(ctx context.Context, url, fieldMask string, body, out any) error {
	b, err := json.Marshal(body)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, googleTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(b))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Goog-Api-Key", g.key)
	req.Header.Set("X-Goog-FieldMask", fieldMask)
	res, err := g.client.Do(req)
	if err != nil {
		g.log.Warn("places: provider call failed", slog.String("url", url), slog.String("err", err.Error()))
		return ErrUnavailable
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		g.log.Warn("places: provider error", slog.String("url", url), slog.Int("status", res.StatusCode))
		return ErrUnavailable
	}
	if err := json.NewDecoder(res.Body).Decode(out); err != nil {
		g.log.Warn("places: bad provider response", slog.String("url", url), slog.String("err", err.Error()))
		return ErrUnavailable
	}
	return nil
}
