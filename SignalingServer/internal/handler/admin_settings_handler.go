package handler

import (
	"errors"
	"gorm.io/gorm"
	"net"
	"net/http"
	"strings"
	"time"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

// AdminSettingsHandler serves /v1/admin/settings. The public slice lives
// in PublicHandler; this is the full record (TURN, SMS credentials, API
// key, etc.).
type AdminSettingsHandler struct {
	settings *service.SettingsService
	bus      *service.EventBus
	audit    *service.AuditService
}

func NewAdminSettingsHandler(s *service.SettingsService, bus *service.EventBus, audit *service.AuditService) *AdminSettingsHandler {
	return &AdminSettingsHandler{settings: s, bus: bus, audit: audit}
}

// Get handles GET /v1/admin/settings.
func (h *AdminSettingsHandler) Get(c *gin.Context) {
	writeAdminSettings(c, h.settings.Get())
}

// Older administrators keep the v1 response. The current UI only needs
// presence indicators; never echo typed credentials into the browser state.
func writeAdminSettings(c *gin.Context, data models.Settings) {
	c.Header("Cache-Control", "no-store")
	if c.Query("redact") != "1" {
		c.JSON(http.StatusOK, data)
		return
	}
	flags := map[string]bool{
		"api_key":               data.APIKey != "",
		"turn_auth_secret":      data.TurnAuthSecret != "",
		"sms_access_key_secret": data.SmsAccessKeySecret != "",
	}
	data.APIKey, data.TurnAuthSecret, data.SmsAccessKeySecret = "", "", ""
	c.JSON(http.StatusOK, struct {
		models.Settings
		Flags    map[string]bool `json:"secret_flags"`
		ClientIP string          `json:"client_ip"`
	}{data, flags, c.ClientIP()})
}

func validateAdminIPs(raw, client string) (valid, includesClient bool) {
	if strings.TrimSpace(raw) == "" {
		return true, true
	}
	current := net.ParseIP(client)
	for _, entry := range strings.Split(raw, "\n") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if addr := net.ParseIP(entry); addr != nil {
			includesClient = includesClient || addr.Equal(current)
		} else if _, prefix, err := net.ParseCIDR(entry); err == nil {
			includesClient = includesClient || prefix.Contains(current)
		} else {
			return false, false
		}
	}
	return true, includesClient
}

type adminSettingsPatch struct {
	Expected           *time.Time `json:"expected_updated_at"`
	ConfirmIPExclusion bool       `json:"confirm_ip_exclusion"`
	SiteEnabled        *bool      `json:"site_enabled"`
	SiteName           *string    `json:"site_name"`
	LoginLogo          *string    `json:"login_logo"`
	SmallLogo          *string    `json:"small_logo"`
	Favicon            *string    `json:"favicon"`
	TurnURLs           *string    `json:"turn_urls"`
	TurnAuthSecret     *string    `json:"turn_auth_secret"`
	TurnCredentialTTL  *int       `json:"turn_credential_ttl"`
	StunURLs           *string    `json:"stun_urls"`
	APIKey             *string    `json:"api_key"`
	AllowedOrigins     *string    `json:"allowed_origins"`
	AdminIPWhitelist   *string    `json:"admin_ip_whitelist"`
	SmsAccessKeyID     *string    `json:"sms_access_key_id"`
	SmsAccessKeySecret *string    `json:"sms_access_key_secret"`
	SmsSignName        *string    `json:"sms_sign_name"`
	SmsTemplateCode    *string    `json:"sms_template_code"`
}

// Update handles PUT /v1/admin/settings. Any change touching TURN/STUN
// fields bumps TurnConfigVersion so hosts pick up the new ICE config on
// their next heartbeat (§2.19).
func (h *AdminSettingsHandler) Update(c *gin.Context) {
	var p adminSettingsPatch
	if err := c.ShouldBindJSON(&p); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	cur := h.settings.Get()
	turnChanged := false
	if p.TurnCredentialTTL != nil && *p.TurnCredentialTTL != cur.TurnCredentialTTL && (*p.TurnCredentialTTL < 300 || *p.TurnCredentialTTL > 604800) {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid TURN credential TTL")
		return
	}
	if p.AdminIPWhitelist != nil && *p.AdminIPWhitelist != cur.AdminIPWhitelist {
		valid, includes := validateAdminIPs(*p.AdminIPWhitelist, c.ClientIP())
		if !valid {
			ProblemBadRequest(c, "INVALID_ADMIN_IP", "Invalid IP or CIDR")
			return
		}
		if !includes && !p.ConfirmIPExclusion {
			ProblemConflict(c, "ADMIN_IP_EXCLUDED", "The current admin IP is outside this list")
			return
		}
	}
	if p.SiteName != nil && *p.SiteName != cur.SiteName && strings.TrimSpace(*p.SiteName) == "" {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "A site name is required")
		return
	}

	applyString := func(dst *string, src *string) {
		if src != nil && *src != *dst {
			*dst = *src
		}
	}

	if p.SiteEnabled != nil {
		cur.SiteEnabled = *p.SiteEnabled
	}
	applyString(&cur.SiteName, p.SiteName)
	applyString(&cur.LoginLogo, p.LoginLogo)
	applyString(&cur.SmallLogo, p.SmallLogo)
	applyString(&cur.Favicon, p.Favicon)

	if p.TurnURLs != nil && cur.TurnURLs != *p.TurnURLs {
		cur.TurnURLs = *p.TurnURLs
		turnChanged = true
	}
	if p.TurnAuthSecret != nil && cur.TurnAuthSecret != *p.TurnAuthSecret {
		cur.TurnAuthSecret = *p.TurnAuthSecret
		turnChanged = true
	}
	if p.TurnCredentialTTL != nil && cur.TurnCredentialTTL != *p.TurnCredentialTTL {
		cur.TurnCredentialTTL = *p.TurnCredentialTTL
		turnChanged = true
	}
	if p.StunURLs != nil && cur.StunURLs != *p.StunURLs {
		cur.StunURLs = *p.StunURLs
		turnChanged = true
	}

	applyString(&cur.APIKey, p.APIKey)
	applyString(&cur.AllowedOrigins, p.AllowedOrigins)
	applyString(&cur.AdminIPWhitelist, p.AdminIPWhitelist)
	applyString(&cur.SmsAccessKeyID, p.SmsAccessKeyID)
	applyString(&cur.SmsAccessKeySecret, p.SmsAccessKeySecret)
	applyString(&cur.SmsSignName, p.SmsSignName)
	applyString(&cur.SmsTemplateCode, p.SmsTemplateCode)

	if turnChanged {
		cur.TurnConfigVersion++
	}

	if err := h.settings.SaveRevision(&cur, p.Expected); err != nil {
		if errors.Is(err, service.ErrSettingsChanged) {
			h.settings.Reload()
			ProblemConflict(c, "CONFIG_CHANGED", "Reload settings before saving")
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	if turnChanged {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type: service.EventTurnConfigChang,
			Data: map[string]interface{}{"turn_config_version": cur.TurnConfigVersion},
		})
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "settings.update", "settings", "", "", c.ClientIP())
	writeAdminSettings(c, cur)
}

// -----------------------------------------------------------------------
// Preset (single-row config distributed to clients)
// -----------------------------------------------------------------------

// AdminPresetHandler serves /v1/admin/preset.
type AdminPresetHandler struct {
	preset *service.PresetService
	audit  *service.AuditService
}

func NewAdminPresetHandler(p *service.PresetService, a *service.AuditService) *AdminPresetHandler {
	return &AdminPresetHandler{preset: p, audit: a}
}

func (h *AdminPresetHandler) Get(c *gin.Context) {
	p, err := h.preset.GetPreset()
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, p)
}

type adminPresetReq struct {
	Expected     *time.Time `json:"expected_updated_at"`
	Notice       string     `json:"notice"`
	Links        string     `json:"links"`
	MinVersion   string     `json:"min_version"`
	WebclientURL string     `json:"webclient_url"`
}

func (h *AdminPresetHandler) Update(c *gin.Context) {
	var req adminPresetReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	p := &models.Preset{
		Notice:       req.Notice,
		Links:        req.Links,
		MinVersion:   req.MinVersion,
		WebclientURL: req.WebclientURL,
	}
	if err := h.preset.UpsertPreset(p, req.Expected); err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemConflict(c, "CONFIG_CHANGED", "Reload the client preset before saving")
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "preset.update", "preset", "", "", c.ClientIP())
	c.JSON(http.StatusOK, p)
}
