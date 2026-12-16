package service

import (
	"context"
	"encoding/json"
	"regexp"
)

// A webhook gets a projection of eligible events, never the account event
// envelope, session-family identifiers, or unfiltered producer data.
type webhookSubscriber struct {
	webhooks *WebhookService
}

func NewWebhookSubscriber(w *WebhookService) EventSubscriber {
	return &webhookSubscriber{webhooks: w}
}

func (s *webhookSubscriber) Name() string { return "webhook" }

func WebhookEvents() []string {
	return []string{EventDeviceOnlineChanged, EventDeviceSecretRotated, EventTurnConfigChang, EventSessionRevoked}
}

var webhookDeviceID = regexp.MustCompile("^[0-9]{9}$")

func webhookEventData(evt Event) map[string]any {
	data := map[string]any{"type": evt.Type}
	switch evt.Type {
	case EventDeviceOnlineChanged, EventDeviceSecretRotated:
		if !webhookDeviceID.MatchString(evt.DeviceID) {
			return nil
		}
		data["device_id"] = evt.DeviceID
		if evt.Type == EventDeviceOnlineChanged {
			online, ok := evt.Data["online"].(bool)
			if !ok {
				return nil
			}
			data["online"] = online
		}
	case EventTurnConfigChang:
		if version, ok := evt.Data["turn_config_version"].(int64); ok {
			data["turn_config_version"] = version
		}
	case EventSessionRevoked:
		// Only announce that a session was revoked.
	default:
		return nil
	}
	return data
}

func (s *webhookSubscriber) HandleEvent(ctx context.Context, evt Event) {
	if data := webhookEventData(evt); data != nil {
		s.webhooks.dispatch(ctx, evt.Type, data)
	}
}

// auditSubscriber writes admin-originated events to the audit_logs table.
// User-scoped business events (device.remark.changed, favorite.added, ...)
// intentionally don't get written — otherwise the table would balloon.
type auditSubscriber struct {
	audit *AuditService
}

func NewAuditSubscriber(a *AuditService) EventSubscriber {
	return &auditSubscriber{audit: a}
}

func (s *auditSubscriber) Name() string { return "audit" }

func (s *auditSubscriber) HandleEvent(ctx context.Context, evt Event) {
	switch evt.Type {
	case EventDeviceSecretRotated,
		EventTurnConfigChang,
		EventSessionRevoked:
	default:
		return
	}
	details, _ := json.Marshal(evt.Data)
	s.audit.Log(ctx, 0, "", evt.Type, "event", evt.DeviceID, string(details), "")
}
