package trip

import (
	"math"

	"github.com/Achno2k/sahyatri/backend/internal/places"
	"github.com/Achno2k/sahyatri/backend/internal/rides"
)

// etaInput is what the ETA needs from a ride.
type etaInput struct {
	phase     string
	distanceM int32
	durationS int32
	polyline  string
	pickup    places.LatLng // origin when the ride has no pickup point
	drop      places.LatLng // destination when the ride has no drop point
}

// eta returns seconds to the pickup (heading) or drop (in_progress), or nils outside those phases
// or when the route has no usable average speed.
//   - heading: straight-line distance to the pickup x 1.3 at the route's average speed.
//   - in_progress: remaining distance along the route to the drop at the route's average speed.
func eta(in etaInput, at places.LatLng) (*int, *string) {
	if in.distanceM <= 0 || in.durationS <= 0 {
		return nil, nil
	}
	speed := float64(in.distanceM) / float64(in.durationS)
	var d float64
	var to string
	switch in.phase {
	case rides.PhaseHeading:
		d, to = places.DistanceM(at, in.pickup)*roadFactor, "pickup"
	case rides.PhaseInProgress:
		d, to = remainingM(decodePolyline(in.polyline), at, in.drop), "drop"
	default:
		return nil, nil
	}
	s := int(math.Round(d / speed))
	return &s, &to
}

// remainingM is the distance from at along line to its end. at is projected onto the nearest segment.
// Without a usable line it falls back to straight line x 1.3 to dst.
func remainingM(line []places.LatLng, at, dst places.LatLng) float64 {
	if len(line) < 2 {
		return places.DistanceM(at, dst) * roadFactor
	}
	best, bestI, bestProj := math.Inf(1), 0, line[0]
	for i := 0; i+1 < len(line); i++ {
		p := project(at, line[i], line[i+1])
		if d := places.DistanceM(at, p); d < best {
			best, bestI, bestProj = d, i, p
		}
	}
	rest := places.DistanceM(bestProj, line[bestI+1])
	for j := bestI + 1; j+1 < len(line); j++ {
		rest += places.DistanceM(line[j], line[j+1])
	}
	return rest
}

// project returns the point on segment a-b nearest to p, on a local flat approximation (fine at city scale).
func project(p, a, b places.LatLng) places.LatLng {
	k := math.Cos(a.Lat * math.Pi / 180)
	ax, ay := a.Lng*k, a.Lat
	bx, by := b.Lng*k, b.Lat
	px, py := p.Lng*k, p.Lat
	dx, dy := bx-ax, by-ay
	l2 := dx*dx + dy*dy
	if l2 == 0 {
		return a
	}
	t := ((px-ax)*dx + (py-ay)*dy) / l2
	t = math.Max(0, math.Min(1, t))
	return places.LatLng{Lat: a.Lat + t*(b.Lat-a.Lat), Lng: a.Lng + t*(b.Lng-a.Lng)}
}

// decodePolyline decodes Google's encoded polyline format (precision 1e5). A malformed tail is ignored.
func decodePolyline(s string) []places.LatLng {
	var out []places.LatLng
	var lat, lng int
	for i := 0; i < len(s); {
		var dv [2]int
		for k := 0; k < 2; k++ {
			shift, result := 0, 0
			for {
				if i >= len(s) {
					return out
				}
				b := int(s[i]) - 63
				i++
				result |= (b & 0x1f) << shift
				shift += 5
				if b < 0x20 {
					break
				}
			}
			if result&1 != 0 {
				dv[k] = ^(result >> 1)
			} else {
				dv[k] = result >> 1
			}
		}
		lat += dv[0]
		lng += dv[1]
		out = append(out, places.LatLng{Lat: float64(lat) / 1e5, Lng: float64(lng) / 1e5})
	}
	return out
}
