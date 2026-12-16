package repository

import (
	"context"
	"strings"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

// DeviceRepository wraps the `devices` table for the v1 schema.
//
// Notable differences from the old repo:
//   - No SetOnline 鈥?`online` is derived from Redis; use PresenceService.
//   - SetLoggedIn flips the user's intent column (not the WS-derived
//     online value).
//   - Listing no longer filters by an `online` column; if a view needs
//     that, it computes it post-query via PresenceService.
type DeviceRepository struct {
	db *gorm.DB
}

func NewDeviceRepository(db *gorm.DB) *DeviceRepository {
	return &DeviceRepository{db: db}
}

func (r *DeviceRepository) DB(ctx context.Context) *gorm.DB {
	return r.db.WithContext(ctx)
}

func (r *DeviceRepository) Create(ctx context.Context, device *models.Device) error {
	return r.db.WithContext(ctx).Create(device).Error
}

func (r *DeviceRepository) GetByDeviceID(ctx context.Context, deviceID string) (*models.Device, error) {
	var d models.Device
	err := r.db.WithContext(ctx).Where("device_id = ?", deviceID).First(&d).Error
	if err != nil {
		return nil, err
	}
	return &d, nil
}

func (r *DeviceRepository) GetByDeviceIDWithUser(ctx context.Context, deviceID string) (*models.Device, error) {
	var d models.Device
	err := r.db.WithContext(ctx).Preload("User").Where("device_id = ?", deviceID).First(&d).Error
	if err != nil {
		return nil, err
	}
	return &d, nil
}

func (r *DeviceRepository) GetByDeviceUUID(ctx context.Context, uuid string) (*models.Device, error) {
	var d models.Device
	err := r.db.WithContext(ctx).Where("device_uuid = ?", uuid).First(&d).Error
	if err != nil {
		return nil, err
	}
	return &d, nil
}

func (r *DeviceRepository) Save(ctx context.Context, device *models.Device) error {
	return r.db.WithContext(ctx).Save(device).Error
}

// UpdateLastSeen bumps last_seen_at to now; called from heartbeat and WS
// auth so the DB has a coarse non-Redis trail for audit/debug.
func (r *DeviceRepository) UpdateLastSeen(ctx context.Context, deviceID string) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("last_seen_at", time.Now().UTC()).Error
}

func (r *DeviceRepository) UpdateDeviceInfo(ctx context.Context, deviceID, os, osVersion, appVersion string) error {
	updates := map[string]interface{}{}
	if os != "" {
		updates["os"] = os
	}
	if osVersion != "" {
		updates["os_version"] = osVersion
	}
	if appVersion != "" {
		updates["app_version"] = appVersion
	}
	if len(updates) == 0 {
		return nil
	}
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Updates(updates).Error
}

func (r *DeviceRepository) UpdateHeartbeatIfStale(ctx context.Context, deviceID, os, osVersion, appVersion string, staleBefore time.Time) error {
	now := time.Now().UTC()
	updates := map[string]interface{}{
		"last_seen_at": now,
	}
	if os != "" {
		updates["os"] = os
	}
	if osVersion != "" {
		updates["os_version"] = osVersion
	}
	if appVersion != "" {
		updates["app_version"] = appVersion
	}
	query := r.db.WithContext(ctx).Model(&models.Device{}).Where("device_id = ?", deviceID).
		Where("last_seen_at IS NULL OR last_seen_at < ? OR (? <> '' AND os IS DISTINCT FROM ?) OR (? <> '' AND os_version IS DISTINCT FROM ?) OR (? <> '' AND app_version IS DISTINCT FROM ?)",
			staleBefore, os, os, osVersion, osVersion, appVersion, appVersion)
	return query.Updates(updates).Error
}

func (r *DeviceRepository) SetLoggedIn(ctx context.Context, deviceID string, intent bool) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("logged_in", intent).Error
}

func (r *DeviceRepository) SetAccessCode(ctx context.Context, deviceID, code string) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("access_code", code).Error
}

func (r *DeviceRepository) SetDeviceSecretHash(ctx context.Context, deviceID, hash string) error {
	result := r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("device_secret_hash", hash)
	if result.Error == nil && result.RowsAffected != 1 {
		return gorm.ErrRecordNotFound
	}
	return result.Error
}

func (r *DeviceRepository) SetMachineFingerprint(ctx context.Context, deviceID, fp string) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("machine_fingerprint", fp).Error
}

func (r *DeviceRepository) SetDeviceName(ctx context.Context, deviceID, name string) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("device_id = ?", deviceID).
		Update("device_name", name).Error
}

// ListByUser returns devices owned by the given user, newest first.
func (r *DeviceRepository) ListByUser(ctx context.Context, userID uint) ([]models.Device, error) {
	var list []models.Device
	err := r.db.WithContext(ctx).
		Where("user_id = ?", userID).
		Order("updated_at DESC").
		Find(&list).Error
	return list, err
}

// The cursor identifies the last device, never a page number.
type AdminListParams struct {
	AfterID     uint
	GroupID     uint
	Limit       int
	Sort, Order string
	Search, OS  string
}

// AdminDeviceKey is the entire projection needed for presence ordering.
// Account data and secrets stay in PostgreSQL for all off-page rows.
type AdminDeviceKey struct {
	ID       uint
	DeviceID string
}

func adminOSAliases(os string) []string {
	value := strings.ToLower(strings.TrimSpace(os))
	for _, aliases := range [][]string{
		{"windows", "win", "win32", "win64", "windows_nt"},
		{"macos", "mac", "mac os", "mac os x", "os x", "osx", "darwin"},
		{"android"}, {"linux"}, {"ios", "ipados"},
		{"unknown", "", "n/a", "-"},
	} {
		for _, alias := range aliases {
			if value == alias {
				return aliases
			}
		}
	}
	return []string{value}
}

func (r *DeviceRepository) adminQuery(ctx context.Context, p AdminListParams) *gorm.DB {
	q := r.db.WithContext(ctx).Model(&models.Device{})
	if search := strings.TrimSpace(p.Search); search != "" {
		like := "%" + strings.NewReplacer("!", "!!", "%", "!%", "_", "!_").Replace(search) + "%"
		q = q.Where("(device_id LIKE ? ESCAPE '!' OR LOWER(device_name) LIKE LOWER(?) ESCAPE '!')", like, like)
	}
	if strings.TrimSpace(p.OS) != "" {
		q = q.Where("LOWER(TRIM(COALESCE(os, ''))) IN ?", adminOSAliases(p.OS))
	}
	if p.GroupID != 0 {
		q = q.Where("device_id IN (SELECT device_id FROM device_group_members WHERE group_id = ?)", p.GroupID)
	}
	return q
}

// Keep nullable columns comparable in both the order and cursor predicate.
// Only these fixed expressions can enter SQL, never an arbitrary field name.
func adminDeviceOrder(q *gorm.DB, p AdminListParams) *gorm.DB {
	column := "id"
	switch p.Sort {
	case "device_id", "created_at", "updated_at":
		column = p.Sort
	case "last_seen_at":
		column = "COALESCE(last_seen_at, '-infinity'::timestamptz)"
	case "os", "app_version", "device_name":
		column = "LOWER(COALESCE(" + p.Sort + ", ''))"
	}
	order, comparison := " DESC", " < "
	if p.Order == "asc" && p.Sort != "online" {
		order, comparison = " ASC", " > "
	}
	if column == "id" {
		if p.AfterID != 0 {
			q = q.Where("id"+comparison+"?", p.AfterID)
		}
		return q.Order("id" + order)
	}
	if p.AfterID != 0 {
		// Existing V1 cursors carry just an ID. Resolve the other part of
		// the composite key in the same statement, including timestamp ties.
		q = q.Where("("+column+", id)"+comparison+"(SELECT "+column+", id FROM devices WHERE id = ?)", p.AfterID)
	}
	return q.Order(column + order + ", id" + order)
}

// ListAdmin keeps the index-backed path for ordinary SQL-only requests.
func (r *DeviceRepository) ListAdmin(ctx context.Context, p AdminListParams) ([]models.Device, int64, error) {
	query := r.adminQuery(ctx, p)
	var total int64
	if err := query.Session(&gorm.Session{}).Count(&total).Error; err != nil {
		return nil, 0, err
	}

	var list []models.Device
	err := adminDeviceOrder(query, p).
		Limit(p.Limit).
		Preload("User").
		Find(&list).Error
	return list, total, err
}

func (r *DeviceRepository) AdminKeys(ctx context.Context, p AdminListParams) ([]AdminDeviceKey, error) {
	// Presence is part of the sort/filter, so SQL must not cut off earlier
	// groups by cursor or limit. Resolve the cursor after applying presence.
	p.AfterID = 0
	var keys []AdminDeviceKey
	err := adminDeviceOrder(r.adminQuery(ctx, p), p).
		Select("id", "device_id").Find(&keys).Error
	return keys, err
}

func (r *DeviceRepository) AdminPageByID(ctx context.Context, ids []uint) ([]models.Device, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	var rows []models.Device
	if err := r.db.WithContext(ctx).Where("id IN ?", ids).Preload("User").Find(&rows).Error; err != nil {
		return nil, err
	}
	index := make(map[uint]int, len(rows))
	for i := range rows {
		index[rows[i].ID] = i
	}
	page := make([]models.Device, 0, len(rows))
	for _, id := range ids {
		if i, ok := index[id]; ok {
			page = append(page, rows[i])
		}
	}
	return page, nil
}

func (r *DeviceRepository) CountSince(ctx context.Context, since time.Time) (int64, error) {
	var n int64
	err := r.db.WithContext(ctx).Model(&models.Device{}).
		Where("created_at >= ?", since).Count(&n).Error
	return n, err
}

// UnbindByUser clears user_id + logged_in for every device of a user.
// Used when a user is hard-deleted (搂2.4 bug闃叉姢).
func (r *DeviceRepository) UnbindByUser(ctx context.Context, userID uint) error {
	return r.db.WithContext(ctx).Model(&models.Device{}).
		Where("user_id = ?", userID).
		Updates(map[string]interface{}{
			"user_id":   nil,
			"logged_in": false,
		}).Error
}
