package handler

import (
	"github.com/gin-gonic/gin"
	"net/http"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/service"
)

func (h *HostHandler) RequestAccess(c *gin.Context) {
	ctx, id, ip := c.Request.Context(), c.Param("device_id"), c.ClientIP()
	if decision, _ := h.rateLimit.CheckVerifyPreflight(ctx, id, ip); decision.Blocked {
		ProblemTooManyRequests(c, ProblemCodeRateLimited, decision.Reason, decision.RetryAfterSec)
		return
	}
	var req service.ManualRequest
	if c.ShouldBindJSON(&req) != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid request")
		return
	}
	host := h.realtime.accessHost(c)
	if host == nil {
		return
	}
	row, token, err := h.realtime.access.Request(ctx, id, host.inviteContext, ip, req)
	if err != nil {
		accessFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusCreated, gin.H{"id": row.ID, "poll_token": token, "expires_at": row.ExpiresAt})
}
func (h *RealtimeHandler) PendingAccess(c *gin.Context) {
	id := middleware.MustDeviceID(c)
	host := h.invitationHost(id)
	items := []service.AccessRequest{}
	if host != nil {
		var err error
		items, err = h.access.Pending(c.Request.Context(), id, host.inviteContext)
		if err != nil {
			accessFailure(c, err)
			return
		}
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(200, gin.H{"items": items})
}
func (h *RealtimeHandler) DecideAccess(c *gin.Context) {
	var req struct {
		Allow     *bool `json:"allow" binding:"required"`
		TrustDays int   `json:"trust_days"`
	}
	if c.ShouldBindJSON(&req) != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Missing decision")
		return
	}
	id := middleware.MustDeviceID(c)
	host := h.accessHost(c)
	if host == nil {
		return
	}
	if err := h.access.Decide(c.Request.Context(), id, host.inviteContext, c.Param("request_id"), *req.Allow, req.TrustDays); err != nil {
		accessFailure(c, err)
		return
	}
	c.Status(204)
}
func (h *RealtimeHandler) PollAccess(cancel bool) gin.HandlerFunc {
	return func(c *gin.Context) {
		var req struct {
			Token string `json:"poll_token" binding:"required,len=64"`
		}
		if c.ShouldBindJSON(&req) != nil {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "Missing poll token")
			return
		}
		host := h.invitationHost(c.Param("device_id"))
		if host == nil {
			accessFailure(c, service.ErrRequestExpired)
			return
		}
		result, err := h.access.Poll(c.Request.Context(), h.tokens, c.Param("device_id"), host.inviteContext, c.Param("request_id"), req.Token, cancel)
		if err != nil {
			accessFailure(c, err)
			return
		}
		c.Header("Cache-Control", "no-store")
		if cancel {
			c.Status(204)
			return
		}
		c.JSON(200, result)
	}
}
