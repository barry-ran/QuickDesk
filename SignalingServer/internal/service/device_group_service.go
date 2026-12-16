package service

import (
	"context"
	"errors"
	"strings"
	"unicode/utf8"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

type DeviceGroupService struct {
	repo *repository.DeviceGroupRepository
}

func NewDeviceGroupService(repo *repository.DeviceGroupRepository) *DeviceGroupService {
	return &DeviceGroupService{repo: repo}
}

var ErrGroupName = errors.New("group name is required")
var ErrGroupLength = errors.New("invalid group field length")

type GroupChanges struct {
	Name        *string `json:"name"`
	Description *string `json:"description"`
	Color       *string `json:"color"`
}

func (p GroupChanges) fields() (map[string]any, error) {
	values := map[string]any{}
	if p.Name != nil {
		name := strings.TrimSpace(*p.Name)
		if name == "" {
			return nil, ErrGroupName
		}
		if utf8.RuneCountInString(name) > 100 {
			return nil, ErrGroupLength
		}
		values["name"] = name
	}
	if p.Description != nil {
		text := strings.TrimSpace(*p.Description)
		if utf8.RuneCountInString(text) > 500 {
			return nil, ErrGroupLength
		}
		values["description"] = text
	}
	if p.Color != nil {
		color := strings.TrimSpace(*p.Color)
		if utf8.RuneCountInString(color) > 20 {
			return nil, ErrGroupLength
		}
		values["color"] = color
	}
	return values, nil
}

func (s *DeviceGroupService) Create(ctx context.Context, group *models.DeviceGroup) error {
	fields, err := (GroupChanges{Name: &group.Name, Description: &group.Description, Color: &group.Color}).fields()
	if err != nil {
		return err
	}
	group.Name = fields["name"].(string)
	group.Description = fields["description"].(string)
	group.Color = fields["color"].(string)
	return s.repo.Create(ctx, group)
}

func (s *DeviceGroupService) Patch(ctx context.Context, id uint, p GroupChanges) (*models.DeviceGroup, error) {
	fields, err := p.fields()
	if err != nil {
		return nil, err
	}
	return s.repo.UpdateFields(ctx, id, fields)
}

func (s *DeviceGroupService) ListWithCounts(ctx context.Context) ([]repository.GroupSummary, error) {
	return s.repo.ListWithCounts(ctx)
}

func (s *DeviceGroupService) GetAll(ctx context.Context) ([]models.DeviceGroup, error) {
	return s.repo.GetAll(ctx)
}

func (s *DeviceGroupService) GetByID(ctx context.Context, id uint) (*models.DeviceGroup, error) {
	return s.repo.GetByID(ctx, id)
}

func (s *DeviceGroupService) Update(ctx context.Context, group *models.DeviceGroup) error {
	updated, err := s.Patch(ctx, group.ID, GroupChanges{Name: &group.Name, Description: &group.Description, Color: &group.Color})
	if err == nil {
		*group = *updated
	}
	return err
}

func (s *DeviceGroupService) Delete(ctx context.Context, id uint) error {
	return s.repo.Delete(ctx, id)
}

func (s *DeviceGroupService) AddDevices(ctx context.Context, groupID uint, deviceIDs []string) error {
	return s.repo.AddDevices(ctx, groupID, deviceIDs)
}

func (s *DeviceGroupService) RemoveDevices(ctx context.Context, groupID uint, deviceIDs []string) error {
	return s.repo.RemoveDevices(ctx, groupID, deviceIDs)
}

func (s *DeviceGroupService) GetDeviceIDs(ctx context.Context, groupID uint) ([]string, error) {
	return s.repo.GetDeviceIDs(ctx, groupID)
}

func (s *DeviceGroupService) CountDevices(ctx context.Context, groupID uint) (int64, error) {
	return s.repo.CountDevices(ctx, groupID)
}
