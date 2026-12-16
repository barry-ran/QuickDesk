package service

import (
	"context"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

type PresetService struct {
	repo *repository.PresetRepository
}

func NewPresetService(repo *repository.PresetRepository) *PresetService {
	return &PresetService{repo: repo}
}

func (s *PresetService) GetPreset() (*models.Preset, error) {
	return s.repo.GetPreset()
}

func (s *PresetService) CanEdit(ctx context.Context, actor uint) (bool, error) {
	return s.repo.CanEdit(ctx, actor)
}

func (s *PresetService) Edit(ctx context.Context, actor uint, expected *time.Time, apply func(*models.Preset) error) (*models.Preset, error) {
	return s.repo.Edit(ctx, actor, expected, apply)
}
