package places

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

// QuoteRepo stores route options (route_quotes).
type QuoteRepo interface {
	Insert(ctx context.Context, q Quote) error
	// Get returns pgx.ErrNoRows for an unknown id.
	Get(ctx context.Context, id uuid.UUID) (Quote, error)
	DeleteExpired(ctx context.Context, before time.Time) error
}

type pgQuoteRepo struct{ q *dbq.Queries }

func NewQuoteRepo(pool *pgxpool.Pool) QuoteRepo { return pgQuoteRepo{dbq.New(pool)} }

func (r pgQuoteRepo) Insert(ctx context.Context, q Quote) error {
	return r.q.PlacesInsertRouteQuote(ctx, dbq.PlacesInsertRouteQuoteParams{
		ID: q.ID, UserID: q.UserID, FromLat: q.From.Lat, FromLng: q.From.Lng, ToLat: q.To.Lat, ToLng: q.To.Lng,
		DistanceM: int32(q.DistanceM), DurationS: int32(q.DurationS), Polyline: q.Polyline, Summary: q.Summary,
		HasTolls: q.HasTolls, ExpiresAt: q.ExpiresAt,
	})
}

func (r pgQuoteRepo) Get(ctx context.Context, id uuid.UUID) (Quote, error) {
	row, err := r.q.PlacesGetRouteQuote(ctx, id)
	if err != nil {
		return Quote{}, err
	}
	return Quote{
		ID: row.ID, UserID: row.UserID, From: LatLng{row.FromLat, row.FromLng}, To: LatLng{row.ToLat, row.ToLng},
		ExpiresAt: row.ExpiresAt,
		RouteAlt: RouteAlt{DistanceM: int(row.DistanceM), DurationS: int(row.DurationS), Summary: row.Summary,
			HasTolls: row.HasTolls, Polyline: row.Polyline},
	}, nil
}

func (r pgQuoteRepo) DeleteExpired(ctx context.Context, before time.Time) error {
	return r.q.PlacesDeleteExpiredRouteQuotes(ctx, before)
}

// Repo is the place data source. The dev implementation is a built-in list of Indian cities.
type Repo interface {
	Cities() []Place
}

type devRepo struct{}

// NewDevRepo returns the built-in city list.
func NewDevRepo() Repo { return devRepo{} }

func (devRepo) Cities() []Place { return cities }

func city(name, state string, lat, lng float64) Place {
	return Place{Name: name, Description: name + ", " + state, Lat: lat, Lng: lng}
}

var cities = []Place{
	city("Mumbai", "Maharashtra", 19.0760, 72.8777),
	city("Delhi", "Delhi", 28.6139, 77.2090),
	city("Bengaluru", "Karnataka", 12.9716, 77.5946),
	city("Hyderabad", "Telangana", 17.3850, 78.4867),
	city("Ahmedabad", "Gujarat", 23.0225, 72.5714),
	city("Chennai", "Tamil Nadu", 13.0827, 80.2707),
	city("Kolkata", "West Bengal", 22.5726, 88.3639),
	city("Pune", "Maharashtra", 18.5204, 73.8567),
	city("Jaipur", "Rajasthan", 26.9124, 75.7873),
	city("Surat", "Gujarat", 21.1702, 72.8311),
	city("Lucknow", "Uttar Pradesh", 26.8467, 80.9462),
	city("Kanpur", "Uttar Pradesh", 26.4499, 80.3319),
	city("Nagpur", "Maharashtra", 21.1458, 79.0882),
	city("Indore", "Madhya Pradesh", 22.7196, 75.8577),
	city("Bhopal", "Madhya Pradesh", 23.2599, 77.4126),
	city("Visakhapatnam", "Andhra Pradesh", 17.6868, 83.2185),
	city("Patna", "Bihar", 25.5941, 85.1376),
	city("Vadodara", "Gujarat", 22.3072, 73.1812),
	city("Ghaziabad", "Uttar Pradesh", 28.6692, 77.4538),
	city("Ludhiana", "Punjab", 30.9010, 75.8573),
	city("Agra", "Uttar Pradesh", 27.1767, 78.0081),
	city("Nashik", "Maharashtra", 19.9975, 73.7898),
	city("Faridabad", "Haryana", 28.4089, 77.3178),
	city("Meerut", "Uttar Pradesh", 28.9845, 77.7064),
	city("Rajkot", "Gujarat", 22.3039, 70.8022),
	city("Varanasi", "Uttar Pradesh", 25.3176, 82.9739),
	city("Amritsar", "Punjab", 31.6340, 74.8723),
	city("Prayagraj", "Uttar Pradesh", 25.4358, 81.8463),
	city("Ranchi", "Jharkhand", 23.3441, 85.3096),
	city("Coimbatore", "Tamil Nadu", 11.0168, 76.9558),
	city("Mysuru", "Karnataka", 12.2958, 76.6394),
	city("Chandigarh", "Chandigarh", 30.7333, 76.7794),
	city("Guwahati", "Assam", 26.1445, 91.7362),
	city("Kochi", "Kerala", 9.9312, 76.2673),
	city("Thiruvananthapuram", "Kerala", 8.5241, 76.9366),
	city("Panaji", "Goa", 15.4909, 73.8278),
	city("Dehradun", "Uttarakhand", 30.3165, 78.0322),
	city("Noida", "Uttar Pradesh", 28.5355, 77.3910),
	city("Gurugram", "Haryana", 28.4595, 77.0266),
	city("Udaipur", "Rajasthan", 24.5854, 73.7125),
	city("Mangaluru", "Karnataka", 12.9141, 74.8560),
	city("Madurai", "Tamil Nadu", 9.9252, 78.1198),
	city("Shimla", "Himachal Pradesh", 31.1048, 77.1734),
	city("Manali", "Himachal Pradesh", 32.2432, 77.1892),
	city("Rishikesh", "Uttarakhand", 30.0869, 78.2676),
}
