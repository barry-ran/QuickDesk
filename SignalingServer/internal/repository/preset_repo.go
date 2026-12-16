package repository

import (
	"context"
	"errors"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

type PresetRepository struct {
	db *gorm.DB
}

func NewPresetRepository(db *gorm.DB) *PresetRepository {
	return &PresetRepository{db: db}
}

func (r *PresetRepository) CanEdit(ctx context.Context, actor uint) (bool, error) {
	return ConfigurationAccess(r.db.WithContext(ctx), actor, false)
}

// Only needed on first access and during infrequent administrative writes.
// A table lock also covers the empty table, where FOR UPDATE locks no rows.
func ensurePreset(tx *gorm.DB, p *models.Preset, expectExisting bool) error {
	if err := tx.Exec("LOCK TABLE presets IN SHARE ROW EXCLUSIVE MODE").Error; err != nil {
		return err
	}
	if err := tx.First(p).Error; !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	if expectExisting {
		return ErrConfigChanged
	}
	return tx.Clauses(clause.Returning{}).Create(p).Error
}

func (r *PresetRepository) GetPreset() (*models.Preset, error) {
	var preset models.Preset
	err := r.db.First(&preset).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		err = r.db.Transaction(func(tx *gorm.DB) error { return ensurePreset(tx, &preset, false) })
	}
	if err != nil {
		return nil, err
	}
	return &preset, nil
}

func (r *PresetRepository) Edit(ctx context.Context, actor uint, expected *time.Time, apply func(*models.Preset) error) (*models.Preset, error) {
	var next models.Preset
	err := r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if _, err := ConfigurationAccess(tx, actor, true); err != nil {
			return err
		}
		if err := ensurePreset(tx, &next, expected != nil); err != nil {
			return err
		}
		if expected != nil && !next.UpdatedAt.Equal(*expected) {
			return ErrConfigChanged
		}
		if err := apply(&next); err != nil {
			return err
		}
		result := ConfigRevision(tx, next.UpdatedAt).Model(&next).Where("updated_at = ?", next.UpdatedAt).
			Select("notice", "links", "min_version", "webclient_url", "updated_at").Updates(&next)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return ErrConfigChanged
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &next, nil
}
