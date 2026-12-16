package handler

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// The event subscriber owns the safe public projection of each event.
type AdminWebhooksHandler struct {
	webhooks *service.WebhookService
	audit    *service.AuditService
}

func NewAdminWebhooksHandler(w *service.WebhookService, a *service.AuditService) *AdminWebhooksHandler {
	return &AdminWebhooksHandler{webhooks: w, audit: a}
}

func webhookFingerprint(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:6])
}

func webhookView(w models.Webhook) gin.H {
	origin := ""
	if u, err := url.Parse(w.URL); err == nil && u.Hostname() != "" && (u.Scheme == "https" || u.Scheme == "http") {
		origin = u.Scheme + "://" + u.Host
	}
	return gin.H{
		"id": w.ID, "name": w.Name, "url": origin, "url_fingerprint": webhookFingerprint(w.URL),
		"secret_set": w.Secret != "", "events": w.Events, "enabled": w.Enabled,
		"last_triggered": w.LastTriggered, "last_status": w.LastStatus,
		"created_at": w.CreatedAt, "updated_at": w.UpdatedAt,
	}
}

// Keep unsupported stored names verbatim until an operator removes them.
// Never convert an old, inactive subscription into a new data disclosure.
func validWebhookEvents(events []string, previous string) bool {
	if len(events) == 0 {
		return false
	}
	var old []string
	_ = json.Unmarshal([]byte(previous), &old)
	for i, event := range events {
		if slices.Contains(events[:i], event) ||
			(!slices.Contains(service.WebhookEvents(), event) && !slices.Contains(old, event)) {
			return false
		}
	}
	return true
}

func (h *AdminWebhooksHandler) validFields(c *gin.Context, w *models.Webhook, newURL bool) bool {
	if w.Name == "" || utf8.RuneCountInString(w.Name) > 100 || utf8.RuneCountInString(w.Secret) > 200 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid name or signing secret")
		return false
	}
	if newURL && !h.webhooks.ValidURL(w.URL) {
		ProblemBadRequest(c, "WEBHOOK_URL_INVALID", "Invalid or blocked destination")
		return false
	}
	return true
}

func webhookError(c *gin.Context, err error) {
	if errors.Is(err, gorm.ErrRecordNotFound) {
		ProblemNotFound(c, ProblemCodeNotFound, "Webhook unavailable, refresh the list")
		return
	}
	ProblemInternal(c, "Webhook storage error")
}

func (h *AdminWebhooksHandler) List(c *gin.Context) {
	items, err := h.webhooks.GetAll(c.Request.Context())
	if err != nil {
		webhookError(c, err)
		return
	}
	rows := make([]gin.H, 0, len(items))
	for _, item := range items {
		rows = append(rows, webhookView(item))
	}
	c.JSON(http.StatusOK, gin.H{"items": rows, "supported_events": service.WebhookEvents()})
}

type webhookCreateReq struct {
	Name    string   `json:"name" binding:"required"`
	URL     string   `json:"url" binding:"required"`
	Secret  string   `json:"secret"`
	Events  []string `json:"events" binding:"required"`
	Enabled *bool    `json:"enabled"`
}

func (h *AdminWebhooksHandler) Create(c *gin.Context) {
	var req webhookCreateReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if !validWebhookEvents(req.Events, "") {
		ProblemBadRequest(c, "WEBHOOK_EVENTS_INVALID", "Select supported webhook events")
		return
	}
	eventsJSON, _ := json.Marshal(req.Events)
	w := &models.Webhook{
		Name:    strings.TrimSpace(req.Name),
		URL:     strings.TrimSpace(req.URL),
		Secret:  req.Secret,
		Events:  string(eventsJSON),
		Enabled: req.Enabled == nil || *req.Enabled,
	}
	if !h.validFields(c, w, true) {
		return
	}
	if err := h.webhooks.Create(c.Request.Context(), w); err != nil {
		webhookError(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "webhook.create", "webhook", strconv.FormatUint(uint64(w.ID), 10), "", c.ClientIP())
	c.JSON(http.StatusCreated, webhookView(*w))
}

func (h *AdminWebhooksHandler) Get(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	w, err := h.webhooks.GetByID(c.Request.Context(), uint(id))
	if err != nil {
		webhookError(c, err)
		return
	}
	c.JSON(http.StatusOK, webhookView(*w))
}

type webhookPatchReq struct {
	Name    *string  `json:"name"`
	URL     *string  `json:"url"`
	Secret  *string  `json:"secret"`
	Events  []string `json:"events"`
	Enabled *bool    `json:"enabled"`
}

func (h *AdminWebhooksHandler) Patch(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	w, err := h.webhooks.GetByID(c.Request.Context(), uint(id))
	if err != nil {
		webhookError(c, err)
		return
	}
	var req webhookPatchReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if req.Name != nil {
		w.Name = strings.TrimSpace(*req.Name)
	}
	if req.URL != nil {
		w.URL = strings.TrimSpace(*req.URL)
		w.LastStatus, w.LastTriggered = 0, nil
	}
	if req.Secret != nil {
		w.Secret = *req.Secret
	}
	if req.Events != nil {
		if !validWebhookEvents(req.Events, w.Events) {
			ProblemBadRequest(c, "WEBHOOK_EVENTS_INVALID", "Select supported webhook events")
			return
		}
		eventsJSON, _ := json.Marshal(req.Events)
		w.Events = string(eventsJSON)
	}
	if req.Enabled != nil {
		w.Enabled = *req.Enabled
	}
	if !h.validFields(c, w, req.URL != nil) {
		return
	}
	if err := h.webhooks.Update(c.Request.Context(), w, req.URL != nil); err != nil {
		webhookError(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "webhook.update", "webhook", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, webhookView(*w))
}

func (h *AdminWebhooksHandler) Delete(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	if err := h.webhooks.Delete(c.Request.Context(), uint(id)); err != nil {
		webhookError(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "webhook.delete", "webhook", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// Test implements POST /v1/admin/webhooks/:id/test — sends a synthetic
// event to let operators verify the endpoint without waiting for a real
// trigger.
func (h *AdminWebhooksHandler) Test(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	w, err := h.webhooks.GetByID(c.Request.Context(), uint(id))
	if err != nil {
		webhookError(c, err)
		return
	}
	if expected := c.GetHeader("X-Webhook-Fingerprint"); expected != "" && expected != webhookFingerprint(w.URL) {
		ProblemConflict(c, "WEBHOOK_CHANGED", "Destination changed, refresh before testing")
		return
	}
	result := h.webhooks.Test(c.Request.Context(), w)
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "webhook.test", "webhook", c.Param("id"), strconv.Itoa(result.HTTPStatus), c.ClientIP())
	if !result.Delivered {
		WriteProblemJSON(c, http.StatusBadGateway, "WEBHOOK_DELIVERY_FAILED", "Delivery failed", "Receiver did not acknowledge delivery", gin.H{"result": result})
		return
	}
	c.JSON(http.StatusOK, result)
}
