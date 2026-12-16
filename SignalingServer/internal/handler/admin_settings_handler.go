package handler

import (
	"errors"
	"net"
	"net/http"
	"strings"
	"time"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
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
	data, canEdit, err := h.settings.ReadAdmin(c.Request.Context(), middleware.MustAdminID(c))
	if err != nil {
		configError(c, err)
		return
	}
	writeAdminSettings(c, data, canEdit)
}

// Older administrators keep the v1 response. The current UI only needs
// presence indicators; never echo typed credentials into the browser state.
func writeAdminSettings(c *gin.Context, data models.Settings, canEdit bool) {
	c.Header("Cache-Control", "no-store")
	if canEdit && c.Query("redact") != "1" {
		c.JSON(http.StatusOK, struct {
			models.Settings
			CanEdit bool `json:"can_edit"`
		}{data, true})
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
		CanEdit  bool            `json:"can_edit"`
		Flags    map[string]bool `json:"secret_flags"`
		ClientIP string          `json:"client_ip"`
	}{data, canEdit, flags, c.ClientIP()})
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

var (
	errInvalidTTL     = errors.New("Invalid TURN credential TTL")
	errInvalidAddress = errors.New("Invalid IP or CIDR")
	errExcluded       = errors.New("The current admin IP is outside this list")
	errEmptySite      = errors.New("A site name is required")
)

func configError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, repository.ErrConfigForbidden):
		ProblemForbidden(c, ProblemCodeForbidden, "Administrator lacks configuration permission")
	case errors.Is(err, repository.ErrConfigChanged):
		ProblemConflict(c, "CONFIG_CHANGED", "Reload configuration before saving")
	case errors.Is(err, errInvalidTTL), errors.Is(err, errEmptySite):
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
	case errors.Is(err, errInvalidAddress):
		ProblemBadRequest(c, "INVALID_ADMIN_IP", err.Error())
	case errors.Is(err, errExcluded):
		ProblemConflict(c, "ADMIN_IP_EXCLUDED", err.Error())
	default:
		ProblemInternal(c, "Configuration unavailable")
	}
}

func (p adminSettingsPatch) apply(cur *models.Settings, clientIP string) (bool, error) {
	turnChanged := false
	if p.TurnCredentialTTL != nil && *p.TurnCredentialTTL != cur.TurnCredentialTTL && (*p.TurnCredentialTTL < 300 || *p.TurnCredentialTTL > 604800) {
		return false, errInvalidTTL
	}
	if p.AdminIPWhitelist != nil && *p.AdminIPWhitelist != cur.AdminIPWhitelist {
		valid, includes := validateAdminIPs(*p.AdminIPWhitelist, clientIP)
		if !valid {
			return false, errInvalidAddress
		}
		if !includes && !p.ConfirmIPExclusion {
			return false, errExcluded
		}
	}
	if p.SiteName != nil && *p.SiteName != cur.SiteName && strings.TrimSpace(*p.SiteName) == "" {
		return false, errEmptySite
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

	return turnChanged, nil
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
	var turnChanged bool
	cur, err := h.settings.Edit(c.Request.Context(), middleware.MustAdminID(c), p.Expected, func(row *models.Settings) error {
		var err error
		turnChanged, err = p.apply(row, c.ClientIP())
		return err
	})
	if err != nil {
		configError(c, err)
		return
	}
	if turnChanged {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type: service.EventTurnConfigChang,
			Data: map[string]interface{}{"turn_config_version": cur.TurnConfigVersion},
		})
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "settings.update", "settings", "", "", c.ClientIP())
	writeAdminSettings(c, cur, true)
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

func writeAdminPreset(c *gin.Context, p *models.Preset, canEdit bool) {
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, struct {
		*models.Preset
		CanEdit bool `json:"can_edit"`
	}{p, canEdit})
}

func (h *AdminPresetHandler) Get(c *gin.Context) {
	canEdit, err := h.preset.CanEdit(c.Request.Context(), middleware.MustAdminID(c))
	if err != nil {
		configError(c, err)
		return
	}
	p, err := h.preset.GetPreset()
	if err != nil {
		configError(c, err)
		return
	}
	writeAdminPreset(c, p, canEdit)
}

type adminPresetReq struct {
	Expected     *time.Time `json:"expected_updated_at"`
	Notice       *string    `json:"notice"`
	Links        *string    `json:"links"`
	MinVersion   *string    `json:"min_version"`
	WebclientURL *string    `json:"webclient_url"`
}

func (h *AdminPresetHandler) Update(c *gin.Context) {
	var req adminPresetReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	// Older editors predate webclient_url. Omitted fields, including the
	// original serialized locale maps, must survive partial writes unchanged.
	p, err := h.preset.Edit(c.Request.Context(), middleware.MustAdminID(c), req.Expected, func(row *models.Preset) error {
		if req.Notice != nil {
			row.Notice = *req.Notice
		}
		if req.Links != nil {
			row.Links = *req.Links
		}
		if req.MinVersion != nil {
			row.MinVersion = *req.MinVersion
		}
		if req.WebclientURL != nil {
			row.WebclientURL = *req.WebclientURL
		}
		return nil
	})
	if err != nil {
		configError(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "preset.update", "preset", "", "", c.ClientIP())
	writeAdminPreset(c, p, true)
}
