package service

import (
	"testing"

	"quickdesk/signaling/internal/models"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

func TestSettingsSeedOnlyBackfillsSQLNull(t *testing.T) {
	seed := EnvSeed{APIKey: "env", TurnURLs: "turn:example.test", SmsKeySecret: "secret", AllowedOrigins: "https://example.test"}
	initial := seed.defaults()
	if initial.SiteName != "QuickDesk" || !initial.SiteEnabled || initial.APIKey != seed.APIKey || initial.TurnCredentialTTL != 86400 {
		t.Fatal("incorrect initial settings")
	}
	empty, existing, ttl := "", "stored", 1800
	row := storedSeed{ID: 1, TurnURLs: &empty, TurnAuthSecret: &empty, StunURLs: &empty, TurnCredentialTTL: &ttl,
		APIKey: &empty, AllowedOrigins: &existing, SmsAccessKeyID: &empty, SmsAccessKeySecret: &empty, SmsSignName: &empty, SmsTemplateCode: &empty}
	if changes := row.missing(initial); len(changes) != 0 {
		t.Fatal("overwrote an intentional empty or existing setting")
	}
	row.APIKey = nil
	row.SmsAccessKeySecret = nil
	row.SmsSignName = nil
	changes := row.missing(initial)
	if len(changes) != 3 || changes["api_key"] != "env" || changes["sms_access_key_secret"] != "secret" || changes["sms_sign_name"] != "" {
		t.Fatal("upgrade must initialize only SQL NULL columns, including empty defaults")
	}
	row.TurnCredentialTTL = new(int)
	changes = row.missing(initial)
	if changes["turn_credential_ttl"] != 86400 || changes["turn_config_version"] == nil {
		t.Fatal("legacy TURN lifetime not repaired")
	}
}

func TestSettingsSeedProjectionUsesActualColumnNames(t *testing.T) {
	db, err := gorm.Open(postgres.New(postgres.Config{}), &gorm.Config{DisableAutomaticPing: true, DryRun: true})
	if err != nil {
		t.Fatal(err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatal(err)
	}
	defer sqlDB.Close()
	q := db.Model(&models.Settings{}).Order("id ASC").Take(&storedSeed{})
	if q.Error != nil {
		t.Fatal(q.Error)
	}
	for key := range (storedSeed{}).missing(EnvSeed{}.defaults()) {
		if key != "turn_config_version" && q.Statement.Schema.LookUpField(key) == nil {
			t.Fatalf("unexpected legacy column %s", key)
		}
	}
}
