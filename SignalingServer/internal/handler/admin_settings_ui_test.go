package handler

import (
	"encoding/json"
	"github.com/gin-gonic/gin"
	"net/http/httptest"
	"quickdesk/signaling/internal/models"
	"strings"
	"testing"
)

func TestAdminSettingsRedaction(t *testing.T) {
	for _, masked := range []bool{false, true} {
		w := httptest.NewRecorder()
		c, _ := gin.CreateTestContext(w)
		path := "/v1/admin/settings"
		if masked {
			path += "?redact=1"
		}
		c.Request = httptest.NewRequest("GET", path, nil)
		settings := models.Settings{APIKey: "mock-a", TurnAuthSecret: "mock-b", SmsAccessKeySecret: "mock-c", SiteName: "lab"}
		writeAdminSettings(c, settings, true)
		var body map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		if body["site_name"] != "lab" || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatal("missing visible field or cache policy")
		}
		if masked {
			if strings.Contains(w.Body.String(), "mock-") {
				t.Fatal("secret sent to browser")
			}
			flags, ok := body["secret_flags"].(map[string]any)
			if !ok || flags["api_key"] != true || flags["turn_auth_secret"] != true || flags["sms_access_key_secret"] != true {
				t.Fatal("secret flags missing")
			}
		} else if body["api_key"] != "mock-a" {
			t.Fatal("legacy response changed")
		}
	}
}
func TestWhitelistEdits(t *testing.T) {
	for _, tt := range []struct {
		raw, ip         string
		valid, includes bool
	}{
		{"", "127.0.0.1", true, true},
		{"10.0.0.0/24\n192.168.2.4", "10.0.0.5", true, true},
		{"192.168.1.11", "10.0.0.5", true, false},
		{"2001:db8::1", "2001:db8:0:0::1", true, true},
		{"2001:db8::/32", "2001:db8::2", true, true},
		{"10.0.0.0/33", "10.0.0.5", false, false},
		{"10.0.0.5\nnot-an-ip", "10.0.0.5", false, false},
	} {
		if a, b := validateAdminIPs(tt.raw, tt.ip); a != tt.valid || b != tt.includes {
			t.Fatalf("%q got %v,%v", tt.raw, a, b)
		}
	}
}

func TestAuditExportText(t *testing.T) {
	for _, value := range []string{"=1+1", "  +1", "@name", "\tvalue", "-10"} {
		if exportText(value) != "'"+value {
			t.Fatalf("unsafe CSV value %q", value)
		}
	}
	if exportText("device.update") != "device.update" {
		t.Fatal("renamed event")
	}
}
