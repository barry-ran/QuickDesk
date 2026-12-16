package repository

import (
	"context"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// AdminUserRepository handles database operations for admin users
type AdminUserRepository struct {
	db *gorm.DB
}

// NewAdminUserRepository creates a new AdminUserRepository
func NewAdminUserRepository(db *gorm.DB) *AdminUserRepository {
	return &AdminUserRepository{db: db}
}

// Create creates a new admin user
func (r *AdminUserRepository) Create(ctx context.Context, user *models.AdminUser) error {
	return r.db.WithContext(ctx).Create(user).Error
}

// GetByID gets an admin user by ID
func (r *AdminUserRepository) GetByID(ctx context.Context, id uint) (*models.AdminUser, error) {
	var user models.AdminUser
	err := r.db.WithContext(ctx).First(&user, id).Error
	if err != nil {
		return nil, err
	}
	return &user, nil
}

// Manage serializes account changes on the enabled super-admin rows. Always
// lock in ID order so two concurrent demotions cannot both see a replacement.
func (r *AdminUserRepository) Manage(ctx context.Context, fn func(*AdminUserRepository, []uint) error) error {
	return r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		var enabled []uint
		if err := tx.Model(&models.AdminUser{}).Where("role = ? AND status = ?", "super_admin", true).
			Order("id ASC").Clauses(clause.Locking{Strength: "UPDATE"}).Pluck("id", &enabled).Error; err != nil {
			return err
		}
		return fn(NewAdminUserRepository(tx), enabled)
	})
}

func (r *AdminUserRepository) GetForUpdate(ctx context.Context, id uint) (*models.AdminUser, error) {
	var user models.AdminUser
	err := r.db.WithContext(ctx).Clauses(clause.Locking{Strength: "UPDATE"}).First(&user, id).Error
	return &user, err
}

// GetByUsername gets an admin user by username
func (r *AdminUserRepository) GetByUsername(ctx context.Context, username string) (*models.AdminUser, error) {
	var user models.AdminUser
	err := r.db.WithContext(ctx).Where("username = ?", username).First(&user).Error
	if err != nil {
		return nil, err
	}
	return &user, nil
}

// GetAll gets all admin users
func (r *AdminUserRepository) GetAll(ctx context.Context) ([]models.AdminUser, error) {
	var users []models.AdminUser
	err := r.db.WithContext(ctx).Order("id ASC").Find(&users).Error
	return users, err
}

// Update updates an admin user
func (r *AdminUserRepository) Update(ctx context.Context, user *models.AdminUser) error {
	return r.db.WithContext(ctx).Model(user).Select("Username", "Password", "Email", "Role", "Status").Updates(user).Error
}

// Delete deletes an admin user
func (r *AdminUserRepository) Delete(ctx context.Context, id uint) error {
	result := r.db.WithContext(ctx).Delete(&models.AdminUser{}, id)
	if result.Error == nil && result.RowsAffected == 0 {
		return gorm.ErrRecordNotFound
	}
	return result.Error
}

// CompleteLogin serializes token issuance with account changes. This keeps
// a just-disabled administrator from minting a new family after revocation.
func (r *AdminUserRepository) CompleteLogin(ctx context.Context, id uint, issue func(*models.AdminUser) error) error {
	return r.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		user, err := NewAdminUserRepository(tx).GetForUpdate(ctx, id)
		if err != nil {
			return err
		}
		if err = issue(user); err != nil {
			return err
		}
		return tx.Model(user).UpdateColumn("last_login", gorm.Expr("NOW()")).Error
	})
}
