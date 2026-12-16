package repository

import (
	"errors"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

var (
	ErrConfigForbidden = errors.New("administrator cannot modify configuration")
	ErrConfigChanged   = errors.New("configuration has changed")
)

// ConfigurationAccess reads the actor from the database, never from browser
// state. Writers lock the actor until commit to serialize demotion or disable.
func ConfigurationAccess(db *gorm.DB, actor uint, write bool) (bool, error) {
	if actor == 0 {
		return false, ErrConfigForbidden
	}
	if write {
		db = db.Clauses(clause.Locking{Strength: "SHARE"})
	}
	var a models.AdminUser
	err := db.Select("role", "status").First(&a, actor).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return false, ErrConfigForbidden
	}
	if err != nil {
		return false, err
	}
	super := a.Role == "super_admin"
	if !a.Status || (!super && (write || a.Role != "admin")) {
		return false, ErrConfigForbidden
	}
	return super, nil
}

// PostgreSQL's timestamptz has microsecond resolution. Make the next value
// strictly greater even during a clock correction or two very close writes.
func ConfigRevision(tx *gorm.DB, previous time.Time) *gorm.DB {
	revision := time.Now().UTC().Truncate(time.Microsecond)
	if !revision.After(previous) {
		revision = previous.UTC().Truncate(time.Microsecond).Add(time.Microsecond)
	}
	return tx.Session(&gorm.Session{NowFunc: func() time.Time { return revision }}).Clauses(clause.Returning{})
}
