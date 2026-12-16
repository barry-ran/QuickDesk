package service

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"slices"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

type WebhookService struct {
	db      *gorm.DB
	targets webhookTargets
	client  *http.Client
	slots   chan struct{}
}

func NewWebhookService(db *gorm.DB) *WebhookService {
	targets := parseWebhookTargets(os.Getenv("WEBHOOK_PRIVATE_CIDRS"))
	return &WebhookService{db: db, targets: targets, client: targets.client(), slots: make(chan struct{}, 16)}
}

func (s *WebhookService) ValidURL(raw string) bool {
	return s.targets.validURL(raw)
}

func (s *WebhookService) Create(ctx context.Context, webhook *models.Webhook) error {
	// GORM's default:true would otherwise override an explicit false.
	enabled := webhook.Enabled
	return s.db.WithContext(ctx).Session(&gorm.Session{Logger: logger.Discard}).Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(webhook).Error; err != nil {
			return err
		}
		if !enabled {
			webhook.Enabled = false
			return tx.Model(webhook).UpdateColumn("enabled", false).Error
		}
		return nil
	})
}

func (s *WebhookService) GetAll(ctx context.Context) ([]models.Webhook, error) {
	var webhooks []models.Webhook
	err := s.db.WithContext(ctx).Order("created_at desc").Find(&webhooks).Error
	return webhooks, err
}

func (s *WebhookService) GetByID(ctx context.Context, id uint) (*models.Webhook, error) {
	var webhook models.Webhook
	err := s.db.WithContext(ctx).First(&webhook, id).Error
	return &webhook, err
}

func (s *WebhookService) Update(ctx context.Context, webhook *models.Webhook, resetStatus bool) error {
	fields := []string{"name", "url", "secret", "events", "enabled"}
	if resetStatus {
		fields = append(fields, "last_status", "last_triggered")
	}
	result := s.db.WithContext(ctx).Session(&gorm.Session{Logger: logger.Discard}).
		Where("updated_at = ?", webhook.UpdatedAt).
		Select(fields).Updates(webhook)
	if result.Error == nil && result.RowsAffected != 1 {
		return gorm.ErrRecordNotFound
	}
	return result.Error
}

func (s *WebhookService) Delete(ctx context.Context, id uint) error {
	result := s.db.WithContext(ctx).Delete(&models.Webhook{}, id)
	if result.Error == nil && result.RowsAffected != 1 {
		return gorm.ErrRecordNotFound
	}
	return result.Error
}

func (s *WebhookService) dispatch(ctx context.Context, event string, data map[string]any) {
	var webhooks []models.Webhook
	if err := s.db.WithContext(ctx).Where("enabled = ?", true).Find(&webhooks).Error; err != nil {
		log.Print("[Webhook] subscription lookup failed")
		return
	}
	for _, wh := range webhooks {
		var events []string
		if json.Unmarshal([]byte(wh.Events), &events) != nil || !slices.Contains(events, event) {
			continue
		}
		select {
		case s.slots <- struct{}{}:
			go func() {
				defer func() { <-s.slots }()
				s.deliver(context.Background(), wh, event, data, 3)
			}()
		default:
			log.Printf("[Webhook] capacity reached, event=%s id=%d", event, wh.ID)
		}
	}
}

type WebhookDelivery struct {
	Delivered  bool      `json:"delivered"`
	HTTPStatus int       `json:"http_status"`
	Reason     string    `json:"reason,omitempty"`
	Triggered  time.Time `json:"last_triggered"`
	Recorded   bool      `json:"recorded"`
}

func (s *WebhookService) send(ctx context.Context, wh models.Webhook, body []byte) (int, string) {
	if !s.ValidURL(wh.URL) {
		return 0, "blocked"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, wh.URL, bytes.NewReader(body))
	if err != nil {
		return 0, "blocked"
	}
	req.Header.Set("Content-Type", "application/json")
	if wh.Secret != "" {
		mac := hmac.New(sha256.New, []byte(wh.Secret))
		mac.Write(body)
		req.Header.Set("X-Webhook-Signature", "sha256="+hex.EncodeToString(mac.Sum(nil)))
	}
	resp, err := s.client.Do(req)
	if err != nil {
		if errors.Is(err, errWebhookBlocked) {
			return 0, "blocked"
		}
		if errors.Is(err, context.DeadlineExceeded) {
			return 0, "timeout"
		}
		return 0, "network"
	}
	resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return resp.StatusCode, "http"
	}
	return resp.StatusCode, ""
}

func (s *WebhookService) deliver(ctx context.Context, wh models.Webhook, event string, data map[string]any, attempts int) WebhookDelivery {
	body, err := json.Marshal(map[string]any{
		"event": event, "timestamp": time.Now().UTC().Format(time.RFC3339), "data": data,
	})
	if err != nil {
		return WebhookDelivery{Reason: "encoding"}
	}
	var result WebhookDelivery
	for attempt := 0; attempt < attempts; attempt++ {
		if attempt > 0 {
			select {
			case <-ctx.Done():
				return result
			case <-time.After(time.Duration(attempt) * 2 * time.Second):
			}
			// A disabled, deleted or edited destination must not receive a
			// delayed retry for an older configuration.
			var count int64
			if err := s.db.WithContext(ctx).Model(&models.Webhook{}).
				Where("id = ? AND enabled = ? AND updated_at = ?", wh.ID, true, wh.UpdatedAt).
				Count(&count).Error; err != nil || count != 1 {
				return result
			}
		}
		result.HTTPStatus, result.Reason = s.send(ctx, wh, body)
		result.Delivered = result.Reason == ""
		if result.Delivered || result.Reason == "blocked" ||
			(result.HTTPStatus != 0 && result.HTTPStatus < 500 && result.HTTPStatus != 429) {
			break
		}
	}
	result.Triggered = time.Now().UTC()
	update := s.db.WithContext(ctx).Model(&models.Webhook{}).
		Where("id = ? AND updated_at = ?", wh.ID, wh.UpdatedAt).
		UpdateColumns(map[string]any{"last_triggered": result.Triggered, "last_status": result.HTTPStatus})
	result.Recorded = update.Error == nil && update.RowsAffected == 1
	if !result.Delivered || !result.Recorded {
		log.Printf("[Webhook] id=%d event=%s status=%d reason=%s recorded=%t", wh.ID, event, result.HTTPStatus, result.Reason, result.Recorded)
	}
	return result
}

// Test sends exactly once and only to the selected saved endpoint. It also
// works for a disabled webhook so administrators can verify it before launch.
func (s *WebhookService) Test(ctx context.Context, webhook *models.Webhook) WebhookDelivery {
	return s.deliver(ctx, *webhook, "webhook.test", map[string]any{"webhook_id": webhook.ID}, 1)
}
