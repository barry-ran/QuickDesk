package repository

import (
	"context"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

type DeviceGroupRepository struct {
	db *gorm.DB
}

func NewDeviceGroupRepository(db *gorm.DB) *DeviceGroupRepository {
	return &DeviceGroupRepository{db: db}
}

func (r *DeviceGroupRepository) Create(ctx context.Context, group *models.DeviceGroup) error {
	return r.db.WithContext(ctx).Create(group).Error
}

func (r *DeviceGroupRepository) GetByID(ctx context.Context, id uint) (*models.DeviceGroup, error) {
	var group models.DeviceGroup
	err := r.db.WithContext(ctx).First(&group, id).Error
	return &group, err
}

func (r *DeviceGroupRepository) GetAll(ctx context.Context) ([]models.DeviceGroup, error) {
	var groups []models.DeviceGroup
	err := r.db.WithContext(ctx).Order("name asc").Find(&groups).Error
	return groups, err
}

// GroupSummary counts only devices still visible in the corresponding
// filtered device list. LEFT JOIN also returns empty groups.
type GroupSummary struct {
	models.DeviceGroup
	DeviceCount int64 `json:"device_count"`
}

func (r *DeviceGroupRepository) ListWithCounts(ctx context.Context) ([]GroupSummary, error) {
	items := make([]GroupSummary, 0)
	err := r.db.WithContext(ctx).Model(&models.DeviceGroup{}).
		Select("device_groups.*, COUNT(devices.id) AS device_count").
		Joins("LEFT JOIN device_group_members ON device_group_members.group_id = device_groups.id").
		Joins("LEFT JOIN devices ON devices.device_id = device_group_members.device_id").
		Group("device_groups.id").
		Order("device_groups.name ASC, device_groups.id ASC").
		Find(&items).Error
	return items, err
}

// Apply only supplied fields. A stale edit must never reinsert a deleted group.
func (r *DeviceGroupRepository) UpdateFields(ctx context.Context, id uint, fields map[string]any) (*models.DeviceGroup, error) {
	if len(fields) == 0 {
		return r.GetByID(ctx, id)
	}
	var group models.DeviceGroup
	result := r.db.WithContext(ctx).Model(&group).Clauses(clause.Returning{}).
		Where("id = ?", id).Updates(fields)
	if result.Error != nil {
		return nil, result.Error
	}
	if result.RowsAffected == 0 {
		return nil, gorm.ErrRecordNotFound
	}
	return &group, nil
}

func (r *DeviceGroupRepository) Update(ctx context.Context, group *models.DeviceGroup) error {
	updated, err := r.UpdateFields(ctx, group.ID, map[string]any{
		"name": group.Name, "description": group.Description, "color": group.Color,
	})
	if err == nil {
		*group = *updated
	}
	return err
}

func (r *DeviceGroupRepository) Delete(ctx context.Context, id uint) error {
	return r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		// Serialize with updateMembers even where legacy tables lack FK constraints.
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Select("id").First(&models.DeviceGroup{}, id).Error; err != nil {
			return err
		}
		if err := tx.Where("group_id = ?", id).Delete(&models.DeviceGroupMember{}).Error; err != nil {
			return err
		}
		return tx.Delete(&models.DeviceGroup{}, id).Error
	})
}

func (r *DeviceGroupRepository) AddDevices(ctx context.Context, groupID uint, deviceIDs []string) error {
	return r.updateMembers(ctx, groupID, deviceIDs, true)
}

func (r *DeviceGroupRepository) RemoveDevices(ctx context.Context, groupID uint, deviceIDs []string) error {
	return r.updateMembers(ctx, groupID, deviceIDs, false)
}

func (r *DeviceGroupRepository) updateMembers(ctx context.Context, groupID uint, ids []string, add bool) error {
	return r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Select("id").
			First(&models.DeviceGroup{}, groupID).Error; err != nil {
			return err
		}
		if !add {
			// Also permit removal of dangling memberships left by legacy deletes.
			return tx.Where("group_id = ? AND device_id IN ?", groupID, ids).Delete(&models.DeviceGroupMember{}).Error
		}
		var found []string
		if err := tx.Model(&models.Device{}).Clauses(clause.Locking{Strength: "KEY SHARE"}).
			Where("device_id IN ?", ids).Order("device_id").Pluck("device_id", &found).Error; err != nil {
			return err
		}
		if len(found) == 0 || len(found) != len(ids) {
			return gorm.ErrRecordNotFound
		}
		members := make([]models.DeviceGroupMember, len(found))
		for i, id := range found {
			members[i] = models.DeviceGroupMember{GroupID: groupID, DeviceID: id}
		}
		return tx.Clauses(clause.OnConflict{
			Columns: []clause.Column{{Name: "group_id"}, {Name: "device_id"}}, DoNothing: true,
		}).CreateInBatches(members, 200).Error
	})
}

func (r *DeviceGroupRepository) GetDeviceIDs(ctx context.Context, groupID uint) ([]string, error) {
	var members []models.DeviceGroupMember
	err := r.db.WithContext(ctx).Where("group_id = ?", groupID).Find(&members).Error
	ids := make([]string, len(members))
	for i, m := range members {
		ids[i] = m.DeviceID
	}
	return ids, err
}

func (r *DeviceGroupRepository) GetGroupsByDevice(ctx context.Context, deviceID string) ([]models.DeviceGroup, error) {
	var groups []models.DeviceGroup
	err := r.db.WithContext(ctx).
		Joins("JOIN device_group_members ON device_group_members.group_id = device_groups.id").
		Where("device_group_members.device_id = ?", deviceID).
		Find(&groups).Error
	return groups, err
}

func (r *DeviceGroupRepository) CountDevices(ctx context.Context, groupID uint) (int64, error) {
	var count int64
	err := r.db.WithContext(ctx).Model(&models.DeviceGroupMember{}).Where("group_id = ?", groupID).Count(&count).Error
	return count, err
}
