package handler

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/pquerna/otp/totp"
	"github.com/redis/go-redis/v9"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

// A local PostgreSQL driver fixture verifies the locking SQL and projects
// the selected account. No credentials or database configuration are used.
type accountFixture struct {
	t        *testing.T
	enabled  []uint
	target   models.AdminUser
	writes   int
	conflict bool
	actor    uint
	tokens   *service.TokenService
	server   *gin.Engine
}

func (f *accountFixture) Connect(context.Context) (driver.Conn, error) { return f, nil }
func (*accountFixture) Driver() driver.Driver                          { return nil }
func (*accountFixture) Close() error                                   { return nil }
func (*accountFixture) Prepare(string) (driver.Stmt, error) {
	return nil, errors.New("unexpected prepare")
}
func (f *accountFixture) Begin() (driver.Tx, error) { return f, nil }
func (*accountFixture) Commit() error               { return nil }
func (*accountFixture) Rollback() error             { return nil }

func (f *accountFixture) QueryContext(_ context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	switch {
	case strings.Contains(query, "FOR UPDATE") && strings.Contains(query, "role = $1 AND status = $2"):
		if !strings.Contains(query, "ORDER BY id ASC FOR UPDATE") || args[0].Value != "super_admin" || args[1].Value != true {
			f.t.Fatalf("unexpected write lock %s", query)
		}
		r := &statsRows{columns: []string{"id"}}
		for _, id := range f.enabled {
			r.values = append(r.values, []driver.Value{int64(id)})
		}
		return r, nil
	case strings.HasPrefix(query, "INSERT INTO"):
		return &statsRows{[]string{"id"}, [][]driver.Value{{int64(10)}}}, nil
	case strings.Contains(query, `FROM "admin_users"`):
		u := f.target
		return &statsRows{[]string{"id", "username", "role", "email", "password", "status", "totp_enabled", "totp_secret"},
			[][]driver.Value{{int64(u.ID), u.Username, u.Role, u.Email, u.Password, u.Status, u.TOTPEnabled, u.TOTPSecret}}}, nil
	default:
		f.t.Fatalf("unexpected account query %s", query)
		return nil, nil
	}
}
func (f *accountFixture) ExecContext(_ context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	if !strings.Contains(query, `"admin_users"`) || !strings.Contains(query, "WHERE") {
		f.t.Fatalf("unsafe update %s", query)
	}
	if f.conflict {
		return driver.RowsAffected(0), nil
	}
	f.writes++
	return driver.RowsAffected(1), nil
}
func newAccountFixture(t *testing.T) *accountFixture {
	f := &accountFixture{t: t, enabled: []uint{1}, actor: 1, target: models.AdminUser{
		ID: 1, Username: "operator", Role: "super_admin", Status: true, Email: "old@example.test", Password: "password-fixture", TOTPSecret: "totp-fixture",
	}}
	sqlDB := sql.OpenDB(f)
	t.Cleanup(func() { sqlDB.Close() })
	db, err := gorm.Open(postgres.New(postgres.Config{Conn: sqlDB}), &gorm.Config{DisableAutomaticPing: true})
	if err != nil {
		t.Fatal(err)
	}
	userService := service.NewAdminUserService(repository.NewAdminUserRepository(db))
	kvs := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: kvs.Addr()})
	t.Cleanup(func() { client.Close() })
	f.tokens = service.NewTokenService(client)
	h := NewAdminAdminsHandler(userService, f.tokens, service.NewAuditService(db))
	f.server = gin.New()
	f.server.Use(func(c *gin.Context) { c.Set("auth.admin_id", f.actor) })
	f.server.GET("/admins", h.List)
	f.server.POST("/admins", h.Create)
	f.server.PATCH("/admins/:id", h.Patch)
	f.server.DELETE("/admins/:id", h.Delete)
	factor := NewAdminTOTPHandler(userService, db)
	f.server.POST("/setup", factor.Setup)
	f.server.POST("/verify", factor.Verify)
	f.server.DELETE("/factor", factor.Delete)
	login := NewAdminAuthHandler(userService, f.tokens, service.NewAuditService(db))
	f.server.POST("/login", login.CreateSession)
	f.server.POST("/complete", login.CreateSessionFromTOTP)
	return f
}

func (f *accountFixture) call(method, path, body string, expected int) map[string]any {
	f.t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	f.server.ServeHTTP(w, req)
	var result map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil || w.Code != expected {
		f.t.Fatalf("%s %s: status %d, expected %d (%v)", method, path, w.Code, expected, err)
	}
	if strings.Contains(w.Body.String(), "password-fixture") || strings.Contains(w.Body.String(), "totp-fixture") {
		f.t.Fatal("account secret in response")
	}
	return result
}

func TestAdminFactorSetupCannotReplaceEnabledSecret(t *testing.T) {
	f := newAccountFixture(t)
	reply := f.call("POST", "/setup", "", 200)
	secret, ok := reply["secret"].(string)
	if !ok || secret == "" || !strings.HasPrefix(reply["qr_uri"].(string), "otpauth://") {
		t.Fatal("invalid enrollment")
	}
	f.target.TOTPSecret = secret
	code, err := totp.GenerateCode(secret, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	body := `{"code":"` + code + `"}`
	f.call("POST", "/verify", `{"code":"invalid"}`, 400)
	f.conflict = true
	f.call("POST", "/verify", body, 409)
	f.conflict = false
	f.call("POST", "/verify", body, 200)
	f.target.TOTPEnabled = true
	previous := f.writes
	result := f.call("POST", "/setup", "", 409)
	if result["code"] != "TOTP_ALREADY_ENABLED" || f.writes != previous {
		t.Fatal("existing factor overwritten")
	}
	f.call("DELETE", "/factor", body, 200)
	f.target.Status = false
	f.call("POST", "/setup", "", 403)
	f.call("DELETE", "/factor", body, 403)
}

func TestAdminSecondFactorRechecksAccountBeforeIssuing(t *testing.T) {
	f := newAccountFixture(t)
	secret := "JBSWY3DPEHPK3PXP"
	f.target.TOTPSecret = secret
	f.target.TOTPEnabled = true
	pass, err := service.HashPassword("fixture-123")
	if err != nil {
		t.Fatal(err)
	}
	f.target.Password = pass
	start := func() string {
		result := f.call("POST", "/login", `{"username":"operator","password":"fixture-123"}`, 401)
		if result["code"] != "TOTP_REQUIRED" {
			t.Fatal("login did not require second step")
		}
		code, err := totp.GenerateCode(secret, time.Now())
		if err != nil {
			t.Fatal(err)
		}
		return `{"totp_code":"` + code + `","pre_token":"` + result["pre_token"].(string) + `"}`
	}
	payload := start()
	f.target.Status = false
	f.call("POST", "/complete", payload, 401)
	f.target.Status = true
	payload = start()
	f.target.Password = "changed"
	f.call("POST", "/complete", payload, 401)
	f.target.Password = pass
	payload = start()
	session := f.call("POST", "/complete", payload, 200)
	if _, err = f.tokens.VerifyAccessToken(context.Background(), service.ScopeAdmin, session["access_token"].(string)); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/complete", payload, 401)
}

func TestAdminAccountGuardsAndLastEnabledSuper(t *testing.T) {
	f := newAccountFixture(t)
	f.actor = 2
	if f.call("GET", "/admins", "", 200)["current_admin_id"] != float64(2) {
		t.Fatal("wrong actor")
	}
	f.call("POST", "/admins", `{"username":"new","password":"fixture-123"}`, 403)
	f.call("PATCH", "/admins/2", `{"role":"super_admin"}`, 403)
	f.call("DELETE", "/admins/1", "", 403)
	f.actor = 1
	for _, body := range []string{`{"status":false}`, `{"role":"admin"}`} {
		if f.call("PATCH", "/admins/1", body, 409)["code"] != "LAST_SUPER_ADMIN" {
			t.Fatal("missing last-super explanation")
		}
	}
	f.call("DELETE", "/admins/1", "", 409)
	if f.writes != 0 {
		t.Fatal("forbidden mutation reached database")
	}
}

func TestAdminPatchClearsEmailAndRevokesSessionsOnlyForSensitiveChanges(t *testing.T) {
	f := newAccountFixture(t)
	f.target.ID = 2
	f.target.Role = "admin"
	ctx := context.Background()
	issue := func() string {
		session, err := f.tokens.IssueSession(ctx, service.ScopeAdmin, 2, service.SessionMetadata{})
		if err != nil {
			t.Fatal(err)
		}
		return session.AccessToken
	}
	key := issue()
	if f.call("PATCH", "/admins/2", `{"status":true}`, 200)["email"] != f.target.Email {
		t.Fatal("omitted email overwritten")
	}
	if f.call("PATCH", "/admins/2", `{"email":""}`, 200)["email"] != "" {
		t.Fatal("email not cleared")
	}
	if _, err := f.tokens.VerifyAccessToken(ctx, service.ScopeAdmin, key); err != nil {
		t.Fatal("profile edit revoked session")
	}
	for _, body := range []string{`{"status":false}`, `{"role":"super_admin"}`, `{"password":"updated-fixture"}`} {
		key = issue()
		f.call("PATCH", "/admins/2", body, 200)
		if _, err := f.tokens.VerifyAccessToken(ctx, service.ScopeAdmin, key); err == nil {
			t.Fatal("old access survived account change")
		}
	}
	key = issue()
	f.enabled = []uint{1, 2}
	f.call("DELETE", "/admins/2", "", 200)
	if _, err := f.tokens.VerifyAccessToken(ctx, service.ScopeAdmin, key); err == nil {
		t.Fatal("old access survived deletion")
	}
}
