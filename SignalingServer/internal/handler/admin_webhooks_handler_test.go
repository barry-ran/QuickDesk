package handler

import (
	"encoding/json"
	"strings"
	"testing"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"
)

func TestAdminWebhookViewRedactsSecretsAndDistinguishesEndpoints(t *testing.T) {
	hook := models.Webhook{URL: "https://private:password@example.org/private?token=private", Secret: "private"}
	first := webhookView(hook)
	body, err := json.Marshal(first)
	if err != nil || strings.Contains(string(body), "private") || first["secret_set"] != true || first["url"] != "https://example.org" {
		t.Fatal("sensitive webhook field in response")
	}
	hook.URL = "https://example.org/other"
	if first["url_fingerprint"] == webhookView(hook)["url_fingerprint"] {
		t.Fatal("distinct destinations share a label")
	}
}

func TestAdminWebhookEventValidationKeepsUnmappedLegacyRows(t *testing.T) {
	if validWebhookEvents(nil, "") || validWebhookEvents([]string{"new_user"}, "") ||
		validWebhookEvents([]string{"webhook.test"}, "") || !validWebhookEvents(service.WebhookEvents(), "") ||
		!validWebhookEvents([]string{"device_online", "device.online.changed"}, "[\"device_online\"]") {
		t.Fatal("unexpected webhook event compatibility")
	}
}
