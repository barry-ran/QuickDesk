package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// AdminUsersHandler serves /v1/admin/users/* — CRUD over business users
// plus the batch / session-revoke / device-count endpoints.
type AdminUsersHandler struct {
	users    *service.UserService
	tokens   *service.TokenService
	bus      *service.EventBus
	audit    *service.AuditService
	presence *service.PresenceService
	db       *gorm.DB
}

func NewAdminUsersHandler(
	users *service.UserService,
	tokens *service.TokenService,
	bus *service.EventBus,
	audit *service.AuditService,
	presence *service.PresenceService,
	db *gorm.DB,
) *AdminUsersHandler {
	return &AdminUsersHandler{users: users, tokens: tokens, bus: bus, audit: audit, presence: presence, db: db}
}

// List handles GET /v1/admin/users with cursor-based pagination (§3.1).
// Supported filters: search, level, status, channel_type.
func (h *AdminUsersHandler) List(c *gin.Context) {
	p := ParseCursor(c)
	p.Sort = service.UserSortField(p.Sort)
	cur, afterKey, err := userCursor(p)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid user cursor")
		return
	}

	var statusFilter *bool
	if s := c.Query("status"); s == "true" || s == "false" {
		v := s == "true"
		statusFilter = &v
	}

	// +1 lookahead to know whether there's a next page.
	users, total, err := h.users.AdminList(c.Request.Context(), service.UserAdminListParams{
		AfterID:     cur.OffsetID,
		AfterKey:    afterKey,
		Limit:       p.Limit + 1,
		Sort:        p.Sort,
		Order:       p.Order,
		Search:      p.Search,
		Level:       c.Query("level"),
		Status:      statusFilter,
		ChannelType: c.Query("channel_type"),
	})
	if errors.Is(err, service.ErrUserCursor) {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid user cursor")
		return
	}
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	next := ""
	if len(users) > p.Limit {
		last := users[p.Limit-1]
		next = nextUserCursor(p, last)
		users = users[:p.Limit]
	}
	c.JSON(http.StatusOK, NewCursorPage(users, next, total))
}

func nextUserCursor(p CursorParams, u models.User) string {
	cur := CursorPayload{OffsetID: u.ID}
	if p.Sort != "id" || p.Order != "desc" {
		cur.Extra = map[string]any{"sort": p.Sort, "order": p.Order, "key": service.UserSortKey(u, p.Sort)}
	}
	return EncodeCursor(cur)
}

func userCursor(p CursorParams) (CursorPayload, *string, error) {
	cur, err := DecodeCursor(p.Cursor)
	if err != nil || p.Cursor != "" && cur.OffsetID == 0 {
		return cur, nil, service.ErrUserCursor
	}
	if cur.Extra == nil {
		return cur, nil, nil
	}
	key, ok := cur.Extra["key"].(string)
	if !ok || cur.Extra["sort"] != p.Sort || cur.Extra["order"] != p.Order {
		return cur, nil, service.ErrUserCursor
	}
	return cur, &key, nil
}

// Get handles GET /v1/admin/users/:id.
func (h *AdminUsersHandler) Get(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	u, err := h.users.GetByID(c.Request.Context(), uint(id))
	if err != nil {
		ProblemNotFound(c, ProblemCodeNotFound, "User not found")
		return
	}
	c.JSON(http.StatusOK, u)
}

// GetDetails bundles the user profile with their active devices +
// sessions + recent connection history (§2.2 admin users/:id/details).
//
// `devices` is enriched: we join UserDevice (binding metadata: remark,
// first_bound_at, last_connect_at, connect_count) with Device (hardware
// metadata: device_uuid, os, os_version, app_version, device_name,
// last_seen_at) and presence (online, logged_in derived).
// The admin web's UserDetailPage table reads device_uuid / os / online /
// last_seen_at from this enriched shape.
func (h *AdminUsersHandler) GetDetails(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	u, err := h.users.GetByID(c.Request.Context(), uint(id))
	if err != nil {
		ProblemNotFound(c, ProblemCodeNotFound, "User not found")
		return
	}
	var userDevices []models.UserDevice
	if err := h.db.WithContext(c.Request.Context()).
		Where("user_id = ? AND status = ?", u.ID, true).
		Find(&userDevices).Error; err != nil {
		ProblemInternal(c, "Could not load device bindings")
		return
	}

	// Enrich each binding with the live Device row + presence.
	deviceIDs := make([]string, 0, len(userDevices))
	for _, ud := range userDevices {
		deviceIDs = append(deviceIDs, ud.DeviceID)
	}
	devicesByID := map[string]*models.Device{}
	if len(deviceIDs) > 0 {
		var devs []models.Device
		if err := h.db.WithContext(c.Request.Context()).
			Where("device_id IN ?", deviceIDs).
			Find(&devs).Error; err != nil {
			ProblemInternal(c, "Could not load devices")
			return
		}
		for i := range devs {
			devicesByID[devs[i].DeviceID] = &devs[i]
		}
	}
	states, err := h.presence.ReadStates(c.Request.Context(), deviceIDs)
	if err != nil {
		ProblemUnavailable(c, ProblemCodePresenceUnavailable)
		return
	}
	enrichedDevices := make([]gin.H, 0, len(userDevices))
	for _, ud := range userDevices {
		row := gin.H{
			"device_id":       ud.DeviceID,
			"remark":          ud.Remark,
			"first_bound_at":  ud.FirstBoundAt,
			"last_connect_at": ud.LastConnectAt,
			"connect_count":   ud.ConnectCount,
			"status":          ud.Status,
		}
		if d := devicesByID[ud.DeviceID]; d != nil {
			row["device_uuid"] = d.DeviceUUID
			row["device_name"] = d.DeviceName
			row["os"] = d.OS
			row["os_version"] = d.OSVersion
			row["app_version"] = d.AppVersion
			row["last_seen_at"] = d.LastSeenAt
			isOnline := states[d.DeviceID].Online
			row["online"] = isOnline
			row["logged_in"] = d.LoggedIn && isOnline
		}
		enrichedDevices = append(enrichedDevices, row)
	}

	var history []models.ConnectionHistory
	if err := h.db.WithContext(c.Request.Context()).
		Where("user_id = ?", u.ID).
		Order("created_at DESC, id DESC").
		Limit(50).
		Find(&history).Error; err != nil {
		ProblemInternal(c, "Could not load connection history")
		return
	}

	// Active sessions (refresh-token families) with their captured
	// user-agent / IP / timestamps.
	sessions := make([]gin.H, 0)
	views, sessionErr := h.tokens.ListSessionsWithMeta(c.Request.Context(), service.ScopeUser, u.ID)
	if sessionErr == nil {
		for _, v := range views {
			sessions = append(sessions, gin.H{
				"id":         v.FamilyID,
				"user_agent": v.Meta.UserAgent,
				"ip":         v.Meta.IP,
				"last_seen":  v.Meta.LastSeen,
				"created_at": v.Meta.CreatedAt,
			})
		}
	}

	c.JSON(http.StatusOK, gin.H{
		"user":               u,
		"devices":            enrichedDevices,
		"sessions":           sessions,
		"sessions_available": sessionErr == nil,
		"connection_history": history,
	})
}

// Create handles POST /v1/admin/users.
type adminCreateUserReq struct {
	Username    string `json:"username" binding:"required"`
	Phone       string `json:"phone"`
	Email       string `json:"email"`
	Password    string `json:"password" binding:"required"`
	Level       string `json:"level"`
	ChannelType string `json:"channel_type"`
	DeviceCount int    `json:"device_count"`
	Status      *bool  `json:"status"`
}

func (h *AdminUsersHandler) Create(c *gin.Context) {
	var req adminCreateUserReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	u, err := h.users.CreateManaged(c.Request.Context(), service.RegisterInput{
		Username: strings.TrimSpace(req.Username), Phone: strings.TrimSpace(req.Phone), Email: strings.TrimSpace(req.Email), Password: req.Password,
	}, req.Level, req.ChannelType, req.DeviceCount, req.Status)
	if err != nil {
		managedUserProblem(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.create", "user", formatUint(u.ID), "", c.ClientIP())
	h.logAdminAction(c, "user_created", u.ID, nil)
	c.JSON(http.StatusCreated, u)
}

// Patch handles PATCH /v1/admin/users/:id.
type adminPatchUserReq struct {
	Username    *string `json:"username"`
	Phone       *string `json:"phone"`
	Email       *string `json:"email"`
	Password    *string `json:"password"`
	Level       *string `json:"level"`
	DeviceCount *int    `json:"device_count"`
	ChannelType *string `json:"channel_type"`
	Status      *bool   `json:"status"`
}

func (h *AdminUsersHandler) Patch(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var req adminPatchUserReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	var u *models.User
	err = h.changeAccounts(c, []uint{uint(id)}, req.revocationReason(), func(users *service.UserService) error {
		var patchErr error
		u, patchErr = users.UpdateManaged(c.Request.Context(), uint(id), service.ManagedPatch{
			Username: req.Username, Phone: req.Phone, Email: req.Email, Password: req.Password,
			Level: req.Level, DeviceCount: req.DeviceCount, ChannelType: req.ChannelType, Status: req.Status,
		})
		return patchErr
	})
	if err != nil {
		managedUserProblem(c, err)
		return
	}
	if req.Password != nil && *req.Password != "" {
		h.logAdminAction(c, "user_password_reset", u.ID, nil)
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.update", "user", formatUint(u.ID), "", c.ClientIP())
	c.JSON(http.StatusOK, u)
}

func (p adminPatchUserReq) revocationReason() string {
	if p.Status != nil && !*p.Status {
		return "admin_user_disabled"
	}
	if p.Password != nil && *p.Password != "" {
		return "admin_password_reset"
	}
	return ""
}

var errSessionRevoke = errors.New("could not end user sessions")

func (h *AdminUsersHandler) revoke(c *gin.Context, id uint) error {
	if err := h.tokens.RevokeAllForSubjectChecked(c.Request.Context(), service.ScopeUser, id); err != nil {
		return errSessionRevoke
	}
	return nil
}

func (h *AdminUsersHandler) notifyRevoked(c *gin.Context, id uint, reason string) {
	h.bus.Publish(c.Request.Context(), service.Event{Type: service.EventSessionRevoked, UserID: id, Data: map[string]any{"reason": reason}})
}

// Do not report a successful password reset or account suspension when old login
// sessions could still be used. The notification follows the database commit.
func (h *AdminUsersHandler) changeAccounts(c *gin.Context, ids []uint, reason string, write func(*service.UserService) error) error {
	if reason == "" {
		return write(h.users)
	}
	err := h.users.Manage(c.Request.Context(), func(users *service.UserService) error {
		if err := write(users); err != nil {
			return err
		}
		for _, id := range ids {
			if err := h.revoke(c, id); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	for _, id := range ids {
		h.notifyRevoked(c, id, reason)
	}
	return nil
}

func managedUserProblem(c *gin.Context, err error) {
	if errors.Is(err, service.ErrManagedFields) {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid account settings")
		return
	}
	writeUserErrorProblem(c, err)
}

// Delete handles DELETE /v1/admin/users/:id.
func (h *AdminUsersHandler) Delete(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	if err := h.changeAccounts(c, []uint{uint(id)}, "admin_user_deleted", func(users *service.UserService) error {
		return users.Delete(c.Request.Context(), uint(id))
	}); err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) || errors.Is(err, service.ErrUserNotFound) {
			ProblemNotFound(c, ProblemCodeNotFound, "User not found")
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.delete", "user", c.Param("id"), "", c.ClientIP())
	h.logAdminAction(c, "user_deleted", uint(id), nil)
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// RevokeSessions handles POST /v1/admin/users/:id/sessions:revoke.
func (h *AdminUsersHandler) RevokeSessions(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	if err := h.revoke(c, uint(id)); err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	h.notifyRevoked(c, uint(id), "admin_forced")
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.sessions.revoke", "user", c.Param("id"), "", c.ClientIP())
	h.logAdminAction(c, "user_sessions_revoked", uint(id), nil)
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// PatchDeviceCount handles PATCH /v1/admin/users/:id/device-count.
func (h *AdminUsersHandler) PatchDeviceCount(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var req struct {
		DeviceCount *int `json:"device_count" binding:"required,gte=0"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if _, err := h.users.UpdateManaged(c.Request.Context(), uint(id), service.ManagedPatch{DeviceCount: req.DeviceCount}); err != nil {
		managedUserProblem(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.device_count", "user", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// Batch handles POST /v1/admin/users:batch.
type adminUsersBatchReq struct {
	IDs []uint `json:"ids" binding:"required"`
	Op  string `json:"op"  binding:"required"`
	// For op=set_level.
	Level string `json:"level"`
}

func (h *AdminUsersHandler) Batch(c *gin.Context) {
	var req adminUsersBatchReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if len(req.IDs) == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "ids required")
		return
	}
	seen := make(map[uint]bool, len(req.IDs))
	for _, id := range req.IDs {
		if id == 0 || seen[id] {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid or duplicate account")
			return
		}
		seen[id] = true
	}
	reason := map[string]string{"delete": "admin_user_deleted", "disable": "admin_user_disabled"}[req.Op]
	if err := h.changeAccounts(c, req.IDs, reason, func(users *service.UserService) error {
		return users.ChangeManagedGroup(c.Request.Context(), req.IDs, req.Op, req.Level)
	}); err != nil {
		managedUserProblem(c, err)
		return
	}
	details, _ := json.Marshal(req)
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "user.batch", "user", "", string(details), c.ClientIP())
	h.logAdminAction(c, "user_batch_updated", 0, map[string]interface{}{"operation": req.Op, "target_count": len(req.IDs)})
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

func (h *AdminUsersHandler) logAdminAction(c *gin.Context, action string, userID uint, fields map[string]interface{}) {
	if fields == nil {
		fields = map[string]interface{}{}
	}
	fields["action"] = action
	fields["admin_id"] = middleware.MustAdminID(c)
	fields["request_id"] = c.GetString("request_id")
	if userID != 0 {
		fields["user_id"] = userID
	}
	observability.Event("admin", "user_action", fields)
}
