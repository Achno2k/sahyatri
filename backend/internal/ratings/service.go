package ratings

import (
	"context"

	"github.com/google/uuid"
)

type Service interface {
	Submit(ctx context.Context, raterID, bookingID uuid.UUID, req SubmitRequest) (RatingSubmitted, error)
	RevealDue(ctx context.Context, bookingID uuid.UUID) error
}

type service struct{ repo Repo }

func NewService(repo Repo) Service { return service{repo} }

func (s service) Submit(ctx context.Context, raterID, bookingID uuid.UUID, req SubmitRequest) (RatingSubmitted, error) {
	r, revealed, err := s.repo.Submit(ctx, raterID, bookingID, req.Stars, req.Comment)
	if err != nil {
		return RatingSubmitted{}, err
	}
	return RatingSubmitted{ID: r.ID, Stars: r.Stars, Comment: r.Comment, Revealed: revealed, CreatedAt: r.CreatedAt.UTC()}, nil
}

func (s service) RevealDue(ctx context.Context, bookingID uuid.UUID) error {
	return s.repo.RevealDue(ctx, bookingID)
}
