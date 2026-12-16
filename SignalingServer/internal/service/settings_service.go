package service

import (
	"context"
	"errors"
	"log"
	"strings"
	"sync"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
	"gorm.io/gorm/logger"
)

// SettingsService provides thread-safe access to system settings with in-memory cache.
// Dynamic settings (ICE, security) are read from the cache, which is refreshed
// whenever settings are updated via the admin API.
type SettingsService struct {
	db      *gorm.DB
	writeMu sync.Mutex
	mu      sync.RWMutex
	cache   *models.Settings
}

func NewSettingsService(db *gorm.DB) *SettingsService {
	s := &SettingsService{db: db}
	s.Reload()
	return s
}

// Reload reads settings from DB into cache.
func (s *SettingsService) Reload() {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	var settings models.Settings
	if err := s.db.First(&settings).Error; err != nil {
		if err == gorm.ErrRecordNotFound {
			settings = models.Settings{
				SiteEnabled:       true,
				SiteName:          "QuickDesk",
				TurnCredentialTTL: 86400,
			}
		} else {
			log.Printf("Failed to load settings: %v", err)
			return
		}
	}
	s.replaceCache(settings)
}

func (s *SettingsService) replaceCache(settings models.Settings) {
	s.mu.Lock()
	s.cache = &settings
	s.mu.Unlock()
}

// Get returns a snapshot of the current settings.
func (s *SettingsService) Get() models.Settings {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.cache == nil {
		return models.Settings{SiteEnabled: true, SiteName: "QuickDesk", TurnCredentialTTL: 86400}
	}
	return *s.cache
}

// ReadAdmin returns a current database revision for the editor. The cached
// read path stays lock-free from I/O for API authentication and heartbeats.
func (s *SettingsService) ReadAdmin(ctx context.Context, actor uint) (models.Settings, bool, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	db := s.db.WithContext(ctx)
	canEdit, err := repository.ConfigurationAccess(db, actor, false)
	if err != nil {
		return models.Settings{}, false, err
	}
	var cur models.Settings
	if err = db.First(&cur).Error; err != nil {
		return models.Settings{}, false, err
	}
	s.replaceCache(cur)
	return cur, canEdit, nil
}

// Edit applies a partial request to the locked row. Older clients have no
// expected revision, so merging their changed fields against that same row
// is important. Publish the cache snapshot only after successful commit.
func (s *SettingsService) Edit(ctx context.Context, actor uint, expected *time.Time, apply func(*models.Settings) error) (models.Settings, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	var next models.Settings
	err := s.db.WithContext(ctx).Session(&gorm.Session{Logger: logger.Discard}).Transaction(func(tx *gorm.DB) error {
		if _, err := repository.ConfigurationAccess(tx, actor, true); err != nil {
			return err
		}
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).First(&next).Error; err != nil {
			return err
		}
		if expected != nil && !expected.Equal(next.UpdatedAt) {
			return repository.ErrConfigChanged
		}
		if err := apply(&next); err != nil {
			return err
		}
		result := repository.ConfigRevision(tx, next.UpdatedAt).Model(&next).
			Where("updated_at = ?", next.UpdatedAt).Select("*").Omit("id", "created_at").Updates(&next)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return repository.ErrConfigChanged
		}
		return nil
	})
	if err != nil {
		return models.Settings{}, err
	}
	s.replaceCache(next)
	return next, nil
}

// EnvSeed holds all .env values for first-run seeding.
type EnvSeed struct {
	TurnURLs, TurnAuthSecret         string
	TurnTTL                          int
	StunURLs, APIKey, AllowedOrigins string
	SmsKeyID, SmsKeySecret           string
	SmsSignName, SmsTemplateCode     string
}

// Use nullable fields for the upgrade read only. SQL NULL marks a column
// added to an old row. A stored empty string is an explicit operator choice.
type storedSeed struct {
	ID                                                               uint
	TurnURLs, TurnAuthSecret, StunURLs                               *string
	TurnCredentialTTL                                                *int
	APIKey, AllowedOrigins                                           *string
	SmsAccessKeyID, SmsAccessKeySecret, SmsSignName, SmsTemplateCode *string
}

func (seed EnvSeed) defaults() models.Settings {
	ttl := seed.TurnTTL
	if ttl <= 0 {
		ttl = 86400
	}
	return models.Settings{
		SiteEnabled: true, SiteName: "QuickDesk",
		TurnURLs: seed.TurnURLs, TurnAuthSecret: seed.TurnAuthSecret, TurnCredentialTTL: ttl,
		StunURLs: seed.StunURLs, APIKey: seed.APIKey, AllowedOrigins: seed.AllowedOrigins,
		SmsAccessKeyID: seed.SmsKeyID, SmsAccessKeySecret: seed.SmsKeySecret,
		SmsSignName: seed.SmsSignName, SmsTemplateCode: seed.SmsTemplateCode,
	}
}

func (row storedSeed) missing(defaults models.Settings) map[string]any {
	changes := map[string]any{}
	fill := func(column string, old *string, initial string) {
		if old == nil {
			changes[column] = initial
		}
	}
	fill("turn_urls", row.TurnURLs, defaults.TurnURLs)
	fill("turn_auth_secret", row.TurnAuthSecret, defaults.TurnAuthSecret)
	fill("stun_urls", row.StunURLs, defaults.StunURLs)
	if row.TurnCredentialTTL == nil || *row.TurnCredentialTTL <= 0 {
		changes["turn_credential_ttl"] = defaults.TurnCredentialTTL
	}
	if len(changes) > 0 {
		changes["turn_config_version"] = gorm.Expr("COALESCE(turn_config_version, 0) + 1")
	}
	fill("api_key", row.APIKey, defaults.APIKey)
	fill("allowed_origins", row.AllowedOrigins, defaults.AllowedOrigins)
	fill("sms_access_key_id", row.SmsAccessKeyID, defaults.SmsAccessKeyID)
	fill("sms_access_key_secret", row.SmsAccessKeySecret, defaults.SmsAccessKeySecret)
	fill("sms_sign_name", row.SmsSignName, defaults.SmsSignName)
	fill("sms_template_code", row.SmsTemplateCode, defaults.SmsTemplateCode)
	return changes
}

// SeedFromEnv runs only at startup. Serialize the empty-table case across
// workers because locking a missing row alone cannot prevent two inserts.
func (s *SettingsService) SeedFromEnv(seed EnvSeed) error {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	var current models.Settings
	err := s.db.Session(&gorm.Session{Logger: logger.Discard}).Transaction(func(tx *gorm.DB) error {
		if err := tx.Exec("LOCK TABLE settings IN SHARE ROW EXCLUSIVE MODE").Error; err != nil {
			return err
		}
		defaults := seed.defaults()
		var row storedSeed
		err := tx.Model(&models.Settings{}).Order("id ASC").Take(&row).Error
		if errors.Is(err, gorm.ErrRecordNotFound) {
			if err = tx.Create(&defaults).Error; err != nil {
				return err
			}
		} else if err != nil {
			return err
		} else if changes := row.missing(defaults); len(changes) > 0 {
			if err = tx.Model(&models.Settings{}).Where("id = ?", row.ID).Updates(changes).Error; err != nil {
				return err
			}
		}
		// PostgreSQL stores microsecond-resolution timestamps. Cache the
		// actual returned revision, not GORM's pre-insert nanoseconds.
		return tx.First(&current).Error
	})
	if err != nil {
		return errors.New("settings startup transaction failed; check database schema and permissions")
	}
	s.replaceCache(current)
	return nil
}

// GetTurnURLs returns TURN URLs as a slice.
func (s *SettingsService) GetTurnURLs() []string {
	return splitLines(s.Get().TurnURLs)
}

func (s *SettingsService) GetTurnAuthSecret() string {
	return s.Get().TurnAuthSecret
}

func (s *SettingsService) GetTurnCredentialTTL() int {
	ttl := s.Get().TurnCredentialTTL
	if ttl <= 0 {
		return 86400
	}
	return ttl
}

// GetStunURLs returns STUN URLs as a slice.
func (s *SettingsService) GetStunURLs() []string {
	return splitLines(s.Get().StunURLs)
}

func (s *SettingsService) GetAPIKey() string {
	return s.Get().APIKey
}

func (s *SettingsService) GetAllowedOrigins() []string {
	return splitLines(s.Get().AllowedOrigins)
}

// SMS getters

func (s *SettingsService) GetSmsAccessKeyID() string     { return s.Get().SmsAccessKeyID }
func (s *SettingsService) GetSmsAccessKeySecret() string { return s.Get().SmsAccessKeySecret }
func (s *SettingsService) GetSmsSignName() string        { return s.Get().SmsSignName }
func (s *SettingsService) GetSmsTemplateCode() string    { return s.Get().SmsTemplateCode }

func (s *SettingsService) IsSmsEnabled() bool {
	st := s.Get()
	return st.SmsAccessKeyID != "" && st.SmsAccessKeySecret != "" &&
		st.SmsSignName != "" && st.SmsTemplateCode != ""
}

// splitLines splits a string by newlines or commas into trimmed non-empty parts.
func splitLines(s string) []string {
	if s == "" {
		return nil
	}
	// Support both newline-separated (from UI) and comma-separated (from .env)
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, ",", "\n")
	parts := strings.Split(s, "\n")
	result := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p != "" {
			result = append(result, p)
		}
	}
	return result
}
