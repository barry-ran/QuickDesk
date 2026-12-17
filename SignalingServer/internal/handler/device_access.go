package handler

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"
)

type accessLogin struct {
	TrustID     string `json:"trust_id"`
	TrustSecret string `json:"trust_secret"`
	Method      string `json:"method" binding:"required"`
	Role        string `json:"role" binding:"required,oneof=view file control"`
	Password    string `json:"password"`
}

func accessFailure(c *gin.Context, err error) {
	switch {
	case errors.Is(err, service.ErrTrustInvalid):
		ProblemForbidden(c, "TRUST_INVALID", "Trusted access is unavailable")
	case errors.Is(err, service.ErrRequestExpired):
		WriteProblem(c, http.StatusGone, "REQUEST_EXPIRED", "Request expired", "Request expired or already consumed")
	case errors.Is(err, service.ErrRequestsDisabled):
		ProblemForbidden(c, "REQUESTS_DISABLED", "Host disabled access requests")
	case errors.Is(err, service.ErrRequestBusy):
		ProblemConflict(c, "REQUEST_BUSY", "Another request is pending")
	case errors.Is(err, service.ErrWeakPassword):
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Password must be 10 to 72 UTF-8 bytes and include letters and digits")
	case errors.Is(err, service.ErrAccessBusy):
		ProblemTooManyRequests(c, ProblemCodeRateLimited, "Try again later", 5)
	case errors.Is(err, service.ErrDeviceNotOwned), errors.Is(err, service.ErrAccessDenied):
		ProblemForbidden(c, ProblemCodeForbidden, "Access denied")
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
	default:
		ProblemInternal(c, "Access service unavailable")
	}
}
func (h *RealtimeHandler) AccessCapabilities(c *gin.Context) {
	id := c.Param("device_id")
	settings, err := h.access.Settings(c.Request.Context(), id)
	if err != nil {
		accessFailure(c, err)
		return
	}
	h.signalMu.RLock()
	host := h.signalHosts[id]
	h.signalMu.RUnlock()
	state, err := h.presence.ReadState(c.Request.Context(), id)
	if err != nil {
		ProblemUnavailable(c, ProblemCodePresenceUnavailable)
		return
	}
	online := host != nil && state.Online
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"version": 2, "online": online, "host_supported": host != nil && host.inviteContext != "",
		"legacy_host": online && host.inviteContext == "", "password_set": settings.PasswordSet,
		"legacy_account": online && !host.accessV2 && settings.LegacyAccount,
		"allow_requests": settings.AllowRequests, "access_code_enabled": settings.CodeEnabled})
}
func (h *RealtimeHandler) AccessSettings(c *gin.Context) {
	id := middleware.MustDeviceID(c)
	var result service.AccessSettings
	var err error
	if c.Request.Method == "PUT" {
		var req service.AccessUpdate
		if c.ShouldBindJSON(&req) != nil {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid settings")
			return
		}
		result, err = h.access.Update(c.Request.Context(), id, req)
	} else {
		result, err = h.access.Settings(c.Request.Context(), id)
	}
	if err != nil {
		accessFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(200, result)
}
func (h *RealtimeHandler) accessHost(c *gin.Context) *signalConn {
	id := c.Param("device_id")
	state, err := h.presence.ReadState(c.Request.Context(), id)
	if err != nil {
		ProblemUnavailable(c, ProblemCodePresenceUnavailable)
		return nil
	}
	if !state.Online {
		ProblemConflict(c, ProblemCodeHostOffline, "Host is offline")
		return nil
	}
	host := h.invitationHost(id)
	if host == nil {
		ProblemConflict(c, "ACCESS_UNSUPPORTED", "Host requires an update")
		return nil
	}
	return host
}
func (h *HostHandler) AccessConnect(c *gin.Context) {
	ctx, id, ip := c.Request.Context(), c.Param("device_id"), c.ClientIP()
	if decision, _ := h.rateLimit.CheckVerifyPreflight(ctx, id, ip); decision.Blocked {
		if decision.Kind == service.VerifyBlockPerIP {
			ProblemTooManyRequests(c, ProblemCodeRateLimited, decision.Reason, decision.RetryAfterSec)
		} else {
			c.Header("Retry-After", strconv.Itoa(decision.RetryAfterSec))
			ProblemForbidden(c, ProblemCodeTooManyAttempts, decision.Reason)
		}
		return
	}
	var req accessLogin
	if c.ShouldBindJSON(&req) != nil || (req.Method != "password" && req.Method != "trusted") {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid method or role")
		return
	}
	host := h.realtime.accessHost(c)
	if host == nil {
		return
	}
	var device *models.Device
	var trust *service.TrustCredential
	var err error
	if req.Method == "trusted" {
		device, trust, err = h.realtime.access.Trusted(ctx, id, req.TrustID, req.TrustSecret, req.Role)
	} else {
		device, err = h.realtime.access.Password(ctx, id, req.Password)
	}
	if err != nil {
		if errors.Is(err, service.ErrTrustInvalid) {
			h.rateLimit.RecordVerifyFailure(ctx, id, ip)
		}
		if errors.Is(err, service.ErrAccessDenied) {
			f, _ := h.rateLimit.RecordVerifyFailure(ctx, id, ip)
			if f.TripsLimit {
				c.Header("Retry-After", strconv.Itoa(f.RetryAfterSec))
				ProblemForbidden(c, ProblemCodeTooManyAttempts, "Too many failed attempts")
				return
			}
			ProblemForbidden(c, ProblemCodeInvalidCode, "Invalid password")
		} else {
			accessFailure(c, err)
		}
		return
	}
	ticket, err := h.realtime.access.Issue(ctx, h.tokens, device, host.inviteContext, req.Role, service.AccessProof{Method: req.Method, TrustID: req.TrustID})
	if err != nil {
		accessFailure(c, err)
		return
	}
	h.rateLimit.ResetVerifyFailures(ctx, id, ip)
	ticket.Trust = trust
	c.Header("Cache-Control", "no-store")
	c.JSON(200, ticket)
}

func (h *RealtimeHandler) AccountConnect(c *gin.Context) {
	var input struct {
		Role string `json:"role" binding:"required,oneof=view file control"`
	}
	if c.ShouldBindJSON(&input) != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid role")
		return
	}
	d, err := h.access.Account(c.Request.Context(), c.Param("device_id"), middleware.MustUserID(c))
	if err != nil {
		accessFailure(c, err)
		return
	}
	host := h.accessHost(c)
	if host == nil {
		return
	}
	ticket, err := h.access.Issue(c.Request.Context(), h.tokens, d, host.inviteContext, input.Role,
		service.AccessProof{Method: "account", Family: middleware.CurrentFamilyID(c)})
	if err != nil {
		accessFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, ticket)
}

func (h *RealtimeHandler) TrustedDevices(c *gin.Context) {
	id, uid := c.Param("device_id"), middleware.MustUserID(c)
	if uid == 0 && (id == "" || middleware.MustDeviceID(c) != id) {
		ProblemForbidden(c, ProblemCodeForbidden, "Access denied")
		return
	}
	rows, err := h.access.ManageTrusted(c.Request.Context(), id, uid, c.Param("trust_id"))
	if err != nil {
		accessFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	if c.Request.Method == "DELETE" {
		c.Status(http.StatusNoContent)
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": rows})
}
