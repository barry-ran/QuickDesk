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

func (r *DeviceGroupRepository) Update(ctx context.Context, group *models.DeviceGroup) error {
	return r.db.WithContext(ctx).Save(group).Error
}

func (r *DeviceGroupRepository) Delete(ctx context.Context, id uint) error {
	return r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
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
