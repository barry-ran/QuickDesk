package service

import (
	"context"
	"errors"
	"strconv"
	"strings"
	"time"

	"gorm.io/gorm"
	"quickdesk/signaling/internal/models"
)

var ErrManagedFields = errors.New("invalid account properties")
var ErrUserCursor = errors.New("invalid user list cursor")

const legacyGlobalChannel = "鍏ㄧ悆"

func UserSortField(field string) string {
	switch field {
	case "created_at", "updated_at", "username", "level", "device_count":
		return field
	default:
		return "id"
	}
}

// UserSortKey stores a typed column value as a string to avoid JSON integer
// rounding. The ID is always included separately as a stable tie breaker.
func UserSortKey(u models.User, field string) string {
	switch field {
	case "created_at":
		return u.CreatedAt.UTC().Format(time.RFC3339Nano)
	case "updated_at":
		return u.UpdatedAt.UTC().Format(time.RFC3339Nano)
	case "username":
		return u.Username
	case "level":
		return u.Level
	case "device_count":
		return strconv.Itoa(u.DeviceCount)
	}
	return ""
}

func parseUserSortKey(field, value string) (any, error) {
	switch field {
	case "created_at", "updated_at":
		return time.Parse(time.RFC3339Nano, value)
	case "device_count":
		return strconv.Atoi(value)
	case "username", "level":
		return value, nil
	}
	return nil, ErrUserCursor
}

func userPage(q *gorm.DB, p UserAdminListParams) (*gorm.DB, error) {
	field := UserSortField(p.Sort)
	direction, op := "DESC", "<"
	if p.Order == "asc" {
		direction, op = "ASC", ">"
	}
	q = q.Order(field + " " + direction)
	if field != "id" {
		q = q.Order("id " + direction)
	}
	if p.AfterID == 0 {
		return q, nil
	}
	if field == "id" {
		return q.Where("id "+op+" ?", p.AfterID), nil
	}
	if p.AfterKey == nil {
		return nil, ErrUserCursor
	}
	value, err := parseUserSortKey(field, *p.AfterKey)
	if err != nil {
		return nil, ErrUserCursor
	}
	return q.Where("("+field+", id) "+op+" (?, ?)", value, p.AfterID), nil
}

func ValidLevel(value string) bool {
	return len(value) == 2 && value[0] == 'V' && value[1] >= '1' && value[1] <= '5'
}

func ValidChannel(value string) bool {
	return value == "全球" || value == "中国大陆"
}

// A disabled account must never be committed as an enabled one. Register's
// GORM default status=true is overridden within this same transaction.
func (s *UserService) CreateManaged(ctx context.Context, in RegisterInput, level, channel string, count int, status *bool) (*models.User, error) {
	if strings.TrimSpace(in.Username) == "" || count < 0 || level != "" && !ValidLevel(level) || channel != "" && !ValidChannel(channel) ||
		in.Email != "" && !ValidateEmail(in.Email) {
		return nil, ErrManagedFields
	}
	if len(in.Password) > 72 {
		return nil, ErrPasswordWeak
	}
	var user *models.User
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		scoped := *s
		scoped.db = tx
		var err error
		user, err = scoped.Register(ctx, in)
		if err != nil {
			return err
		}
		fields := map[string]any{"device_count": count}
		if level != "" {
			fields["level"] = level
		}
		if channel != "" {
			fields["channel_type"] = channel
		}
		if status != nil {
			fields["status"] = *status
		}
		if err := tx.Model(user).Updates(fields).Error; err != nil {
			return err
		}
		return tx.First(user, user.ID).Error
	})
	return user, err
}

type ManagedPatch struct {
	Username, Phone, Email, Password, Level, ChannelType *string
	DeviceCount                                          *int
	Status                                               *bool
}

func (p ManagedPatch) updates() (map[string]any, error) {
	fields := map[string]any{}
	if p.Username != nil {
		name := strings.TrimSpace(*p.Username)
		if name == "" {
			return nil, ErrManagedFields
		}
		fields["username"] = name
	}
	if p.Phone != nil {
		phone := strings.TrimSpace(*p.Phone)
		if phone != "" && !ValidatePhone(phone) {
			return nil, ErrPhoneInvalid
		}
		fields["phone"] = phone
	}
	if p.Email != nil {
		email := strings.TrimSpace(*p.Email)
		if email != "" && !ValidateEmail(email) {
			return nil, ErrManagedFields
		}
		fields["email"] = email
	}
	if p.Level != nil {
		if !ValidLevel(*p.Level) {
			return nil, ErrManagedFields
		}
		fields["level"] = *p.Level
	}
	if p.DeviceCount != nil {
		if *p.DeviceCount < 0 {
			return nil, ErrManagedFields
		}
		fields["device_count"] = *p.DeviceCount
	}
	if p.ChannelType != nil {
		if !ValidChannel(*p.ChannelType) {
			return nil, ErrManagedFields
		}
		fields["channel_type"] = *p.ChannelType
	}
	if p.Status != nil {
		fields["status"] = *p.Status
	}
	if p.Password != nil && *p.Password != "" {
		if len(*p.Password) > 72 || ValidatePassword(*p.Password) != nil {
			return nil, ErrPasswordWeak
		}
		hash, err := HashPassword(*p.Password)
		if err != nil {
			return nil, err
		}
		fields["password"] = hash
	}
	return fields, nil
}

// Manage runs a multi-step admin operation in one SQL transaction. Session
// invalidation can fail the write before an account change is committed.
func (s *UserService) Manage(ctx context.Context, action func(*UserService) error) error {
	return s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		scoped := *s
		scoped.db = tx.Session(&gorm.Session{DisableNestedTransaction: true})
		return action(&scoped)
	})
}

// Validate the entire patch before writing. Password and profile changes use
// one statement. Notifications are sent only after a successful commit.
func (s *UserService) UpdateManaged(ctx context.Context, id uint, p ManagedPatch) (*models.User, error) {
	fields, err := p.updates()
	if err != nil {
		return nil, err
	}
	var user models.User
	err = s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := tx.First(&user, id).Error; err != nil {
			if errors.Is(err, gorm.ErrRecordNotFound) {
				return ErrUserNotFound
			}
			return err
		}
		for _, check := range []struct {
			field    string
			conflict error
		}{
			{"username", ErrUsernameTaken}, {"phone", ErrPhoneTaken}, {"email", ErrEmailTaken},
		} {
			if value, ok := fields[check.field].(string); ok && value != "" {
				var count int64
				if err := tx.Model(&models.User{}).Where("id <> ? AND "+check.field+" = ?", id, value).Count(&count).Error; err != nil {
					return err
				}
				if count != 0 {
					return check.conflict
				}
			}
		}
		if len(fields) == 0 {
			return nil
		}
		result := tx.Model(&user).Updates(fields)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return ErrUserNotFound
		}
		return tx.First(&user, id).Error
	})
	return &user, err
}

// ChangeManagedGroup updates all selected accounts or none if the list is stale.
func (s *UserService) ChangeManagedGroup(ctx context.Context, ids []uint, op, level string) error {
	if len(ids) == 0 {
		return ErrManagedFields
	}
	if op == "delete" {
		return s.deleteUsers(ctx, ids)
	}
	fields := map[string]any{}
	switch op {
	case "enable", "disable":
		fields["status"] = op == "enable"
	case "set_level":
		if !ValidLevel(level) {
			return ErrManagedFields
		}
		fields["level"] = level
	default:
		return ErrManagedFields
	}
	return s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		result := tx.Model(&models.User{}).Where("id IN ?", ids).Updates(fields)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != int64(len(ids)) {
			return ErrUserNotFound
		}
		return nil
	})
}
