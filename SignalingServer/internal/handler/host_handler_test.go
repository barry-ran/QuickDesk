package handler

import (
	"context"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
)

func TestHostRecoversFromStorageOutageWithExistingCredentials(t *testing.T) {
	secrets := service.NewDeviceSecretService()
	hash, err := secrets.Hash("valid")
	if err != nil {
		t.Fatal(err)
	}
	var unavailable, missing bool
	db := statsDB(t, func(query string, _ []driver.NamedValue) (driver.Rows, error) {
		if unavailable {
			return nil, errors.New("private database error")
		}
		if strings.Contains(query, "user_devices") {
			return &statsRows{columns: []string{"remark"}}, nil
		}
		rows := &statsRows{columns: []string{"device_id", "user_id", "device_secret_hash", "access_code"}}
		if !missing {
			rows.values = [][]driver.Value{{"123", int64(7), hash, "correct"}}
		}
		return rows, nil
	})
	db.Config.SkipDefaultTransaction = true
	if err := db.Callback().Update().Replace("gorm:update", func(tx *gorm.DB) { tx.RowsAffected = 1 }); err != nil {
		t.Fatal(err)
	}
	store := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: store.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	repo := repository.NewDeviceRepository(db)
	devices := service.NewDeviceService(repo, secrets)
	p := service.NewPresenceService(client, "test")
	bus := service.NewEventBus(client)
	watcher := service.NewPresenceWatcher(client, bus, p, repo)
	host := NewHostHandler(devices, service.NewTokenService(client), p, watcher, &service.SettingsService{}, service.NewRateLimitService(client), bus, nil)
	account := NewDeviceHandler(devices, nil, nil, p, bus, db)
	router := gin.New()
	auth := middleware.NewDeviceAuth(devices).Required()
	router.POST("/devices/:device_id/heartbeat", auth, host.Heartbeat)
	router.POST("/devices/:device_id/signal-tokens", auth, host.IssueHostSignalToken)
	router.POST("/devices/:device_id/access-code:verify", host.VerifyAccessCode)
	router.GET("/me/devices", func(c *gin.Context) { c.Set("auth.user_id", uint(7)) }, account.ListMine)
	check := func(path, secret string, want int, code string) {
		t.Helper()
		method := http.MethodPost
		if path == "/me/devices" {
			method = http.MethodGet
		}
		r := httptest.NewRequest(method, path, strings.NewReader(`{"code":"correct"}`))
		r.Header.Set("Authorization", "Bearer "+secret)
		w := httptest.NewRecorder()
		router.ServeHTTP(w, r)
		var body map[string]any
		if w.Code != want || json.Unmarshal(w.Body.Bytes(), &body) != nil || strings.Contains(w.Body.String(), "private") {
			t.Fatalf("%s returned HTTP %d, expected %d without database details", path, w.Code, want)
		}
		if code != "" && body["code"] != code {
			t.Fatalf("%s returned code=%v, want=%s", path, body["code"], code)
		}
		if method == http.MethodGet && want == 200 && body["items"].([]any)[0].(map[string]any)["online"] != true {
			t.Fatal("device still offline after recovery")
		}
	}
	const heartbeat = "/devices/123/heartbeat"
	const signal = "/devices/123/signal-tokens"
	const verify = "/devices/123/access-code:verify"
	unavailable = true
	for _, path := range []string{heartbeat, signal, verify} {
		check(path, "valid", 503, "SERVICE_UNAVAILABLE")
	}
	unavailable, missing = false, true
	check(heartbeat, "valid", 404, "DEVICE_NOT_FOUND")
	missing = false
	check(heartbeat, "wrong", 401, "DEVICE_SECRET_INVALID")
	check(verify, "", 409, "HOST_OFFLINE")
	const key = "qd:presence:device:123:ws_instances"
	store.Set(key, "wrong type")
	check("/me/devices", "", 503, "PRESENCE_UNAVAILABLE")
	check(verify, "", 503, "PRESENCE_UNAVAILABLE")
	store.Del(key)
	if err := p.MarkWSConnected(context.Background(), "123"); err != nil {
		t.Fatal(err)
	}
	check(heartbeat, "valid", 200, "")
	check(signal, "valid", 200, "")
	check(verify, "", 200, "")
	check("/me/devices", "", 200, "")
}

func TestSessionStoreOutageDoesNotRejectCredentials(t *testing.T) {
	store := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: store.Addr(), MaxRetries: -1})
	t.Cleanup(func() { _ = client.Close() })
	tokens := service.NewTokenService(client)
	session, err := tokens.IssueSession(context.Background(), service.ScopeUser, 7, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	router := gin.New()
	auth := &AuthHandler{tokens: tokens}
	router.POST("/devices", middleware.NewUserAuth(tokens).Required(), func(c *gin.Context) { c.Status(200) })
	router.POST("/refresh", auth.RefreshToken)
	check := func(path string, status int) {
		t.Helper()
		body, _ := json.Marshal(map[string]string{"refresh_token": session.RefreshToken})
		req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(string(body)))
		req.Header.Set("Authorization", "Bearer "+session.AccessToken)
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		if w.Code != status {
			t.Fatalf("%s returned %d, expected %d", path, w.Code, status)
		}
	}
	store.SetError("ERR temporarily unavailable")
	check("/devices", 503)
	check("/refresh", 503)
	store.SetError("")
	check("/devices", 200)
	check("/refresh", 200)
	session.AccessToken = "expired"
	session.RefreshToken = "expired"
	check("/devices", 401)
	check("/refresh", 401)
}
