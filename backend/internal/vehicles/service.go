package vehicles

import (
	"context"

	"github.com/google/uuid"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

type Service interface {
	List(ctx context.Context, ownerID uuid.UUID) (List, error)
	Create(ctx context.Context, ownerID uuid.UUID, c Create) (Vehicle, error)
	Patch(ctx context.Context, ownerID, id uuid.UUID, p Patch) (Vehicle, error)
	Delete(ctx context.Context, ownerID, id uuid.UUID) error
}

type service struct{ repo Repo }

func NewService(repo Repo) Service { return service{repo} }

func (s service) List(ctx context.Context, ownerID uuid.UUID) (List, error) {
	rows, err := s.repo.List(ctx, ownerID)
	if err != nil {
		return List{}, err
	}
	out := List{Items: make([]Vehicle, 0, len(rows))}
	for _, v := range rows {
		out.Items = append(out.Items, toVehicle(v))
	}
	return out, nil
}

func (s service) Create(ctx context.Context, ownerID uuid.UUID, c Create) (Vehicle, error) {
	v, err := s.repo.Create(ctx, dbq.CreateVehicleParams{
		ID: uuid.Must(uuid.NewV7()), OwnerID: ownerID, Make: c.Make, Model: c.Model, Color: c.Color,
		Plate: c.Plate, PassengerSeats: *c.PassengerSeats,
	})
	if err != nil {
		return Vehicle{}, err
	}
	return toVehicle(v), nil
}

func (s service) Patch(ctx context.Context, ownerID, id uuid.UUID, p Patch) (Vehicle, error) {
	v, err := s.repo.Patch(ctx, dbq.PatchVehicleParams{
		ID: id, OwnerID: ownerID, Make: p.Make.Ptr(), Model: p.Model.Ptr(), Color: p.Color.Ptr(),
		Plate: p.Plate.Ptr(), PassengerSeats: p.PassengerSeats.Ptr(),
	})
	if err != nil {
		return Vehicle{}, err
	}
	return toVehicle(v), nil
}

func (s service) Delete(ctx context.Context, ownerID, id uuid.UUID) error {
	return s.repo.Delete(ctx, id, ownerID)
}
