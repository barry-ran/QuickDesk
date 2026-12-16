package service

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

type webhookTransport func(*http.Request) (*http.Response, error)

func (f webhookTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func webhookTestService(t *testing.T) *WebhookService {
	t.Helper()
	db, err := gorm.Open(postgres.New(postgres.Config{}), &gorm.Config{
		DisableAutomaticPing: true, SkipDefaultTransaction: true, Logger: logger.Discard,
	})
	if err != nil {
		t.Fatal(err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sqlDB.Close() })
	if err := db.Callback().Update().Replace("gorm:update", func(tx *gorm.DB) { tx.RowsAffected = 1 }); err != nil {
		t.Fatal(err)
	}
	return NewWebhookService(db)
}

func TestWebhookTargetsAllowOnlyExplicitPrivateNetworks(t *testing.T) {
	targets := parseWebhookTargets("127.0.0.0/8,0.0.0.0/0,10.0.0.0/7,192.168.5.0/24,fd20::/64,bad")
	for _, raw := range []string{
		"http://127.0.0.1", "https://localhost", "http://10.0.0.2", "http://169.254.169.254",
		"http://[::1]", "http://[::ffff:127.0.0.1]", "http://[fe80::1]", "http://192.168.6.1",
		"http://[fd21::2]", "http://127.0.0.1:66666", "file:///tmp/test", "https://user:pass@example.org",
		"http://100.100.100.200", "http://0.0.0.0", "http://[64:ff9b::7f00:1]",
	} {
		if targets.validURL(raw) {
			t.Errorf("accepted %s", raw)
		}
	}
	for _, raw := range []string{"https://receiver.example", "http://192.168.5.3:8080/h", "https://[fd20::3]/events"} {
		if !targets.validURL(raw) {
			t.Errorf("rejected %s", raw)
		}
	}
}

func TestWebhookManualDeliveryAcknowledgesOnlyChosenEndpoint(t *testing.T) {
	s := webhookTestService(t)
	hook := models.Webhook{ID: 17, URL: "https://unit.invalid/path", Secret: "test-key", Enabled: false}
	for _, status := range []int{204, 302, 500, 0} {
		calls := 0
		s.client.Transport = webhookTransport(func(req *http.Request) (*http.Response, error) {
			calls++
			body, _ := io.ReadAll(req.Body)
			mac := hmac.New(sha256.New, []byte(hook.Secret))
			mac.Write(body)
			if req.URL.String() != hook.URL || req.Method != http.MethodPost ||
				req.Header.Get("X-Webhook-Signature") != "sha256="+hex.EncodeToString(mac.Sum(nil)) ||
				!strings.Contains(string(body), "\"event\":\"webhook.test\"") ||
				!strings.Contains(string(body), "\"webhook_id\":17") {
				t.Fatal("unexpected target, payload, or signature")
			}
			if status == 0 {
				return nil, context.DeadlineExceeded
			}
			return &http.Response{StatusCode: status, Body: http.NoBody,
				Header: http.Header{"Location": []string{"https://other.invalid/"}}}, nil
		})
		result := s.Test(context.Background(), &hook)
		if calls != 1 || result.HTTPStatus != status || result.Delivered != (status == 204) ||
			!result.Recorded || (status == 0 && result.Reason != "timeout") {
			t.Fatalf("calls=%d result=%+v", calls, result)
		}
	}
}

func TestWebhookEventProjectionAndRouting(t *testing.T) {
	s := webhookTestService(t)
	if err := s.db.Callback().Query().Replace("gorm:query", func(tx *gorm.DB) {
		*tx.Statement.Dest.(*[]models.Webhook) = []models.Webhook{
			{ID: 1, URL: "https://selected.invalid/", Enabled: true, Events: "[\"device.online.changed\"]"},
			{ID: 2, URL: "https://legacy.invalid/", Enabled: true, Events: "[\"device_online\"]"},
		}
	}); err != nil {
		t.Fatal(err)
	}
	stamped := make(chan []byte, 2)
	var calls atomic.Int32
	s.client.Transport = webhookTransport(func(req *http.Request) (*http.Response, error) {
		calls.Add(1)
		if req.URL.Host != "selected.invalid" {
			t.Error("unrelated receiver contacted")
		}
		body, _ := io.ReadAll(req.Body)
		stamped <- body
		return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
	})
	evt := Event{
		UserID: 1234, DeviceID: "123456789",
		Data: map[string]any{"family_id": "private", "username": "private", "secret": "private",
			"logged_in": true, "online": false, "access_code": "private", "turn_config_version": int64(4)},
	}
	for _, name := range WebhookEvents() {
		evt.Type = name
		public := webhookEventData(evt)
		buf, err := json.Marshal(public)
		if err != nil || public == nil || strings.Contains(string(buf), "private") ||
			strings.Contains(string(buf), "user_id") || strings.Contains(string(buf), "logged_in") ||
			(name == EventSessionRevoked && len(public) != 1) {
			t.Fatalf("incorrect projection for %s", name)
		}
	}
	evt.Type = EventDeviceAccessCodeChanged
	if webhookEventData(evt) != nil {
		t.Fatal("private event exposed")
	}
	evt.Type = EventDeviceOnlineChanged
	NewWebhookSubscriber(s).HandleEvent(context.Background(), evt)
	select {
	case body := <-stamped:
		if !strings.Contains(string(body), "\"online\":false") || strings.Contains(string(body), "private") {
			t.Fatal("incorrect event payload")
		}
	case <-time.After(time.Second):
		t.Fatal("event not delivered")
	}
	deadline := time.Now().Add(time.Second)
	for len(s.slots) != 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if calls.Load() != 1 || len(s.slots) != 0 {
		t.Fatalf("unexpected dispatch count or pending delivery: %d", calls.Load())
	}
}
