package places

// LatLng is a WGS84 point.
type LatLng struct {
	Lat float64 `json:"lat"`
	Lng float64 `json:"lng"`
}

// Place is one autocomplete suggestion.
type Place struct {
	Name        string  `json:"name"`
	Description string  `json:"description"`
	Lat         float64 `json:"lat"`
	Lng         float64 `json:"lng"`
}

// Route is a driving route between two points.
type Route struct {
	DistanceM int    `json:"distance_m"`
	DurationS int    `json:"duration_s"`
	Polyline  string `json:"polyline"`
}

type placesResponse struct {
	Items []Place `json:"items"`
}

// ValidLatLng reports whether lat and lng are in range.
func ValidLatLng(lat, lng float64) bool {
	return lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
}
