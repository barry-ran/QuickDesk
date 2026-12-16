package service

import (
	"context"
	"errors"
	"log/slog"
	"strconv"
	"strings"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

type AuditService struct {
	db *gorm.DB
}

func NewAuditService(db *gorm.DB) *AuditService {
	return &AuditService{db: db}
}

func (s *AuditService) Log(ctx context.Context, adminID uint, adminUsername, action, resourceType, resourceID, details, ip string) {
	// Resolve the actor at write time. A future rename must not rewrite history.
	if adminID != 0 && adminUsername == "" {
		var actor models.AdminUser
		if err := s.db.WithContext(ctx).Select("username").First(&actor, adminID).Error; err == nil {
			adminUsername = actor.Username
		}
	}
	entry := &models.AuditLog{
		AdminID:       adminID,
		AdminUsername: adminUsername,
		Action:        action,
		ResourceType:  resourceType,
		ResourceID:    resourceID,
		Details:       details,
		IP:            ip,
		CreatedAt:     time.Now(),
	}
	if err := s.db.WithContext(ctx).Create(entry).Error; err != nil {
		slog.Error("failed to record admin action", "admin_id", adminID, "action", action)
	}
}

// AuditListParams is the cursor-keyset filter used by GET /v1/admin/audit-logs.
type AuditListParams struct {
	AfterID                      uint
	Limit                        int
	Action, AdminUsername        string
	DateFrom, DateTo, DateBefore string
	Export                       bool
}

var ErrAuditRange = errors.New("invalid audit date range")
var ErrAuditLimit = errors.New("too many records to export")

// date_to remains inclusive for old clients. New calendar ranges use a local
// midnight converted to RFC3339 as the exclusive upper bound, date_before.
func auditFilters(db *gorm.DB, p AuditListParams) (*gorm.DB, error) {
	query := db.Model(&models.AuditLog{})
	if p.Action != "" {
		query = query.Where("action = ?", p.Action)
	}
	if actor := strings.TrimSpace(p.AdminUsername); actor != "" {
		if id, err := strconv.ParseUint(strings.TrimPrefix(actor, "#"), 10, 32); strings.HasPrefix(actor, "#") && err == nil {
			query = query.Where("admin_id = ?", id)
		} else {
			name := "%" + strings.NewReplacer("\\", "\\\\", "%", "\\%", "_", "\\_").Replace(actor) + "%"
			// Older records sometimes only have an ID. Allow a search by the current
			// name without displaying it as the historical name.
			query = query.Where("(admin_username ILIKE ? OR (COALESCE(admin_username,'')='' AND admin_id IN (SELECT id FROM admin_users WHERE username ILIKE ?)))", name, name)
		}
	}
	if p.DateTo != "" && p.DateBefore != "" {
		return nil, ErrAuditRange
	}
	var start time.Time
	if p.DateFrom != "" {
		value, err := time.Parse(time.RFC3339, p.DateFrom)
		if err != nil {
			return nil, ErrAuditRange
		}
		start = value
		query = query.Where("created_at >= ?", start)
	}
	if p.DateTo != "" || p.DateBefore != "" {
		end, op := p.DateTo, "created_at <= ?"
		if p.DateBefore != "" {
			end, op = p.DateBefore, "created_at < ?"
		}
		value, err := time.Parse(time.RFC3339, end)
		if err != nil || value.Before(start) || p.DateBefore != "" && value.Equal(start) {
			return nil, ErrAuditRange
		}
		query = query.Where(op, value)
	}
	return query, nil
}

func (s *AuditService) List(ctx context.Context, p AuditListParams) ([]models.AuditLog, int64, error) {
	query, err := auditFilters(s.db.WithContext(ctx), p)
	if err != nil {
		return nil, 0, err
	}

	var total int64
	if err := query.Session(&gorm.Session{}).Count(&total).Error; err != nil {
		return nil, 0, err
	}

	if p.Export && total > int64(p.Limit) {
		return nil, total, ErrAuditLimit
	}
	if p.AfterID > 0 {
		query = query.Where("id < ?", p.AfterID)
	}
	var logs []models.AuditLog
	limit := p.Limit
	if p.Export {
		limit++
	}
	err = query.Order("id DESC").Limit(limit).Find(&logs).Error
	if p.Export && len(logs) > p.Limit {
		return nil, total, ErrAuditLimit
	}
	return logs, total, err
}
