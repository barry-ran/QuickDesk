package handler

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"net/http/httptest"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

// Run the PostgreSQL query builder, HTTP access checks and cache lifecycle
// against local row projections. Only connection management is shared with
// the account fixture. This driver cannot access an external database.
type configFixture struct {
	*accountFixture
	role             string
	active           bool
	settings, preset map[string]driver.Value
	cache            *service.SettingsService
	locks            int
}

func (f *configFixture) Connect(context.Context) (driver.Conn, error) { return f, nil }
func (f *configFixture) ExecContext(_ context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	if strings.HasPrefix(query, "LOCK TABLE ") {
		return driver.RowsAffected(0), nil
	}
	if strings.HasPrefix(query, `UPDATE "settings"`) {
		f.apply(query, args, f.settings)
		return driver.RowsAffected(1), nil
	}
	f.t.Fatalf("unexpected configuration write %s", query)
	return nil, nil
}

var configParameter = regexp.MustCompile(`"([a-z_]+)"=\$(\d+)`)

func (f *configFixture) apply(query string, args []driver.NamedValue, row map[string]driver.Value) {
	f.writes++
	set, where, ok := strings.Cut(query, " WHERE ")
	if !ok {
		f.t.Fatal("missing configuration WHERE clause")
	}
	previous := row["updated_at"].(time.Time)
	for _, match := range configParameter.FindAllStringSubmatch(set, -1) {
		n, _ := strconv.Atoi(match[2])
		row[match[1]] = args[n-1].Value
	}
	if strings.Contains(query, "RETURNING") {
		next := row["updated_at"].(time.Time)
		if !strings.Contains(where, "updated_at = $") || !next.After(previous) || next.Nanosecond()%1000 != 0 {
			f.t.Fatalf("non-monotonic write: %s", query)
		}
	}
}
func projected(row map[string]driver.Value) *statsRows {
	if row == nil {
		return &statsRows{columns: []string{"id"}}
	}
	var names []string
	var values []driver.Value
	for k, v := range row {
		names = append(names, k)
		values = append(values, v)
	}
	return &statsRows{names, [][]driver.Value{values}}
}

func (f *configFixture) initialRow(query string, args []driver.NamedValue) map[string]driver.Value {
	_, rest, ok := strings.Cut(query, "(")
	columns, _, _ := strings.Cut(rest, ")")
	names := strings.Split(columns, ",")
	if !ok || len(names) != len(args) {
		f.t.Fatalf("unexpected initial INSERT %s", query)
	}
	row := map[string]driver.Value{"id": int64(1)}
	for i, name := range names {
		value := args[i].Value
		if stamp, ok := value.(time.Time); ok {
			value = stamp.Truncate(time.Microsecond)
		}
		row[strings.Trim(name, "\"")] = value
	}
	f.writes++
	return row
}
func (f *configFixture) QueryContext(_ context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	switch {
	case strings.Contains(query, `FROM "admin_users"`):
		if strings.Contains(query, "FOR SHARE") {
			f.locks++
		}
		return projected(map[string]driver.Value{"role": f.role, "status": f.active}), nil
	case strings.Contains(query, `FROM "settings"`):
		return projected(f.settings), nil
	case strings.Contains(query, `FROM "presets"`):
		return projected(f.preset), nil
	case strings.HasPrefix(query, `INSERT INTO "settings"`):
		f.settings = f.initialRow(query, args)
		return projected(f.settings), nil
	case strings.HasPrefix(query, `INSERT INTO "presets"`):
		if !strings.Contains(query, "RETURNING *") {
			f.t.Fatal("first preset did not request database revision")
		}
		f.preset = f.initialRow(query, args)
		return projected(f.preset), nil
	case strings.HasPrefix(query, `UPDATE "settings"`):
		f.apply(query, args, f.settings)
		return projected(f.settings), nil
	case strings.HasPrefix(query, `UPDATE "presets"`):
		f.apply(query, args, f.preset)
		return projected(f.preset), nil
	case strings.HasPrefix(query, `INSERT INTO "audit_logs"`):
		return projected(map[string]driver.Value{"id": int64(9)}), nil
	default:
		f.t.Fatalf("unexpected configuration query %s", query)
		return nil, nil
	}
}
func newConfigFixture(t *testing.T) *configFixture {
	// Future, exact microsecond: an update must advance even on a clock skew.
	stamp := time.Date(2100, 1, 1, 0, 0, 0, 154321000, time.UTC)
	f := &configFixture{accountFixture: &accountFixture{t: t}, role: "super_admin", active: true,
		settings: map[string]driver.Value{"id": int64(1), "site_enabled": true, "site_name": "QuickDesk", "updated_at": stamp,
			"turn_urls": "", "stun_urls": "", "turn_credential_ttl": int64(3600), "allowed_origins": "",
			"api_key": "mock-api", "turn_auth_secret": "mock-turn", "sms_access_key_secret": "mock-sms",
			"sms_access_key_id": "", "sms_sign_name": "", "sms_template_code": ""},
		preset: map[string]driver.Value{"id": int64(1), "updated_at": stamp, "webclient_url": "https://example.test/",
			"notice": `{"zh_CN":"公告","en_US":"Notice","fr_FR":"Information"}`, "links": `{"zh_CN":[],"en_US":[]}`},
	}
	sqlDB := sql.OpenDB(f)
	t.Cleanup(func() { sqlDB.Close() })
	db, err := gorm.Open(postgres.New(postgres.Config{Conn: sqlDB}), &gorm.Config{DisableAutomaticPing: true})
	if err != nil {
		t.Fatal(err)
	}
	f.cache = service.NewSettingsService(db)
	audit := service.NewAuditService(db)
	settings := NewAdminSettingsHandler(f.cache, nil, audit)
	presets := NewAdminPresetHandler(service.NewPresetService(repository.NewPresetRepository(db)), audit)
	f.server = gin.New()
	f.server.Use(func(c *gin.Context) { c.Set("auth.admin_id", uint(1)) })
	f.server.GET("/settings", settings.Get)
	f.server.PUT("/settings", settings.Update)
	f.server.GET("/preset", presets.Get)
	f.server.PUT("/preset", presets.Update)
	return f
}
func TestAdminConfigurationAuthorizationIsIndependentOfQuery(t *testing.T) {
	f := newConfigFixture(t)
	f.role = "admin"
	for _, path := range []string{"/settings", "/settings?redact=1", "/preset"} {
		read := f.call("GET", path, "", 200)
		if read["can_edit"] != false {
			t.Fatal("regular administrator received edit permission")
		}
		raw, _ := json.Marshal(read)
		if strings.Contains(string(raw), "mock-") {
			t.Fatal("secret disclosed to regular administrator")
		}
		f.call("PUT", path, `{}`, 403)
	}
	if f.writes != 0 || f.locks != 3 {
		t.Fatal("write authorization not locked")
	}
	f.role = "super_admin"
	f.active = false
	f.call("GET", "/settings", "", 403)
	f.call("PUT", "/preset", `{}`, 403)
	f.active = true
	data := f.call("GET", "/settings", "", 200)
	if data["api_key"] != "mock-api" || data["can_edit"] != true {
		t.Fatal("old super administrator contract broken")
	}
}
func TestConfigurationEditsPreserveOmissionsAndRejectStaleWriters(t *testing.T) {
	f := newConfigFixture(t)
	for _, path := range []string{"/settings?redact=1", "/preset"} {
		current := f.call("GET", path, "", 200)
		stamp := current["updated_at"].(string)
		payload := `{"expected_updated_at":"` + stamp + `","site_name":"Example","min_version":"1.0"}`
		updated := f.call("PUT", path, payload, 200)
		if updated["updated_at"] == stamp || updated["can_edit"] != true {
			t.Fatal("expected new revision")
		}
		if path == "/preset" {
			if updated["min_version"] != "1.0" || updated["notice"] != current["notice"] || updated["webclient_url"] != current["webclient_url"] {
				t.Fatal("legacy field lost")
			}
		} else if updated["site_name"] != "Example" || updated["api_key"] != "" || f.cache.Get().APIKey != "mock-api" {
			t.Fatal("redaction or preserved key incorrect")
		}
		if result := f.call("PUT", path, payload, 409); result["code"] != "CONFIG_CHANGED" {
			t.Fatal("stale writer not rejected")
		}
	}
	if result := f.call("PUT", "/settings", `{"admin_ip_whitelist":"10.1.2.3"}`, 409); result["code"] != "ADMIN_IP_EXCLUDED" {
		t.Fatal("missing IP exclusion warning")
	}
	f.call("PUT", "/settings", `{"site_enabled":false,"api_key":""}`, 200)
	if s := f.cache.Get(); s.SiteEnabled || s.APIKey != "" || s.SiteName != "Example" {
		t.Fatal("legacy patch overwrote omitted settings")
	}
}
func TestConfigurationFirstInstallUsesStoredRevisions(t *testing.T) {
	f := newConfigFixture(t)
	f.settings = nil
	f.preset = nil
	if err := f.cache.SeedFromEnv(service.EnvSeed{APIKey: "initial", TurnTTL: 3600}); err != nil {
		t.Fatal(err)
	}
	if settings := f.cache.Get(); settings.APIKey != "initial" || settings.TurnCredentialTTL != 3600 || settings.UpdatedAt != f.settings["updated_at"] {
		t.Fatal("incorrect first install")
	}
	current := f.call("GET", "/preset", "", 200)
	stamp := current["updated_at"].(string)
	if stamp != f.preset["updated_at"].(time.Time).Format(time.RFC3339Nano) {
		t.Fatal("returned preset revision differs from stored value")
	}
	f.call("PUT", "/preset", `{"expected_updated_at":"`+stamp+`","min_version":"1.0"}`, 200)
	if f.writes != 3 {
		t.Fatal("unexpected duplicate first-install writes")
	}
}

func TestSettingsUpgradeDoesNotRefillClearedSecretsOnRestart(t *testing.T) {
	f := newConfigFixture(t)
	f.settings["api_key"] = ""
	f.settings["sms_access_key_secret"] = nil
	seed := service.EnvSeed{APIKey: "not-restored", SmsKeySecret: "upgrade"}
	if err := f.cache.SeedFromEnv(seed); err != nil {
		t.Fatal(err)
	}
	if s := f.cache.Get(); s.APIKey != "" || s.SmsAccessKeySecret != "upgrade" || s.TurnAuthSecret != "mock-turn" {
		t.Fatal("SQL NULL and explicit empty string confused")
	}
	seed.SmsKeySecret = "other"
	if err := f.cache.SeedFromEnv(seed); err != nil {
		t.Fatal(err)
	}
	if f.writes != 1 || f.cache.Get().SmsAccessKeySecret != "upgrade" {
		t.Fatal("unnecessary second seed write")
	}
}
func TestSettingsRevisionConcurrentWriters(t *testing.T) {
	f := newConfigFixture(t)
	stamp := f.cache.Get().UpdatedAt.Format(time.RFC3339Nano)
	results := make(chan int, 2)
	for _, name := range []string{"one", "two"} {
		go func() {
			w := httptest.NewRecorder()
			req := httptest.NewRequest("PUT", "/settings", strings.NewReader(`{"site_name":"`+name+`","expected_updated_at":"`+stamp+`"}`))
			f.server.ServeHTTP(w, req)
			results <- w.Code
		}()
	}
	a, b := <-results, <-results
	if !(a == 200 && b == 409 || a == 409 && b == 200) || f.writes != 1 {
		t.Fatalf("expected one winner, got %d %d", a, b)
	}
}
