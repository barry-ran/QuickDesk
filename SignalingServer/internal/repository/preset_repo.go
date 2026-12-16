package repository

import (
	"gorm.io/gorm/clause"
	"quickdesk/signaling/internal/models"
	"time"

	"gorm.io/gorm"
)

type PresetRepository struct {
	db *gorm.DB
}

func NewPresetRepository(db *gorm.DB) *PresetRepository {
	return &PresetRepository{db: db}
}

// GetPreset returns the single preset row, creating a default one if none exists.
func (r *PresetRepository) GetPreset() (*models.Preset, error) {
	var preset models.Preset
	result := r.db.First(&preset)
	if result.Error != nil {
		if result.Error == gorm.ErrRecordNotFound {
			preset = models.Preset{
				Notice:     "",
				Links:      "",
				MinVersion: "",
			}
			if err := r.db.Create(&preset).Error; err != nil {
				return nil, err
			}
			return &preset, nil
		}
		return nil, result.Error
	}
	return &preset, nil
}

// UpsertPreset updates the single preset row, or creates it if not exists.
func (r *PresetRepository) UpsertPreset(preset *models.Preset, expected *time.Time) error {
	var existing models.Preset
	result := r.db.First(&existing)
	if result.Error != nil {
		if result.Error == gorm.ErrRecordNotFound && expected == nil {
			return r.db.Create(preset).Error
		}
		return result.Error
	}
	existing.Notice = preset.Notice
	existing.Links = preset.Links
	existing.MinVersion = preset.MinVersion
	existing.WebclientURL = preset.WebclientURL
	query := r.db.Model(&existing).Where("id = ?", existing.ID).Clauses(clause.Returning{})
	if expected != nil {
		query = query.Where("updated_at = ?", *expected)
	}
	saved := query.Select("notice", "links", "min_version", "webclient_url", "updated_at").Updates(&existing)
	if saved.Error != nil {
		return saved.Error
	}
	if saved.RowsAffected == 0 {
		return gorm.ErrRecordNotFound
	}
	*preset = existing
	return nil
}
