package handler

import (
	"errors"
	"log"
	"net/http"
	"regexp"
	"strconv"
	"strings"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// AdminDevicesHandler serves /v1/admin/devices/* 鈥?list, detail, force
// unbind, secret rotation, and hard delete.
type AdminDevicesHandler struct {
	devices  *service.DeviceService
	presence *service.PresenceService
	bus      *service.EventBus
	audit    *service.AuditService
	db       *gorm.DB
}

func NewAdminDevicesHandler(
	devices *service.DeviceService,
	presence *service.PresenceService,
	bus *service.EventBus,
	audit *service.AuditService,
	db *gorm.DB,
) *AdminDevicesHandler {
	return &AdminDevicesHandler{
		devices:  devices,
		presence: presence,
		bus:      bus,
		audit:    audit,
		db:       db,
	}
}

func (h *AdminDevicesHandler) List(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	var online *bool
	switch strings.ToLower(strings.TrimSpace(c.Query("online"))) {
	case "":
	case "true", "1":
		value := true
		online = &value
	case "false", "0":
		value := false
		online = &value
	default:
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "online must be true or false")
		return
	}
	var groupID uint64
	if raw := c.Query("group_id"); raw != "" {
		groupID, err = strconv.ParseUint(raw, 10, 32)
		if err != nil || groupID == 0 {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "expected a positive group_id")
			return
		}
	}
	var prior *service.AdminDeviceAnchor
	if cur.Extra != nil {
		status, ok := cur.Extra["online"].(bool)
		prefix, _ := cur.Extra["prefix"].(string)
		if !ok || len(prefix) != 43 || cur.OffsetID == 0 {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid device cursor")
			return
		}
		prior = &service.AdminDeviceAnchor{Online: status, Prefix: prefix}
	}
	page, err := h.devices.ListAdmin(c.Request.Context(), service.DeviceAdminListParams{
		AfterID: cur.OffsetID,
		GroupID: uint(groupID),
		Limit:   p.Limit + 1,
		Sort:    p.Sort,
		Order:   p.Order,
		Search:  p.Search,
		OS:      c.Query("os"),
	}, online, h.presence, prior)
	if err != nil {
		if errors.Is(err, service.ErrDeviceListChanged) {
			ProblemConflict(c, "DEVICE_LIST_CHANGED", "Device list changed. Refresh from the first page.")
			return
		}
		log.Printf("[AdminDevices] list: %v", err)
		if errors.Is(err, service.ErrPresenceUnavailable) {
			WriteProblem(c, http.StatusServiceUnavailable, "presence_unavailable", "Presence unavailable", "Retry the device list later")
			return
		}
		ProblemInternal(c, "Device list unavailable")
		return
	}
	devs := page.Devices
	next := ""
	if len(devs) > p.Limit {
		last := devs[p.Limit-1]
		cursor := CursorPayload{OffsetID: last.ID}
		if page.Next != nil {
			cursor.Extra = map[string]any{"online": page.Next.Online, "prefix": page.Next.Prefix}
		}
		next = EncodeCursor(cursor)
		devs = devs[:p.Limit]
	}

	items := make([]gin.H, 0, len(devs))
	for i := range devs {
		d := &devs[i]
		items = append(items, deviceAdminJSON(d, page.States[d.DeviceID]))
	}
	c.JSON(http.StatusOK, NewCursorPage(items, next, page.Total))
}

// deviceAdminJSON adds the cross-cutting derived fields admin views care
// about. `logged_in` is the *derived* value (intent AND online), matching
// the shape used elsewhere in the v1 API (§2.2).
func deviceAdminJSON(d *models.Device, state service.PresenceState) gin.H {
	out := gin.H{
		"id":               d.ID,
		"device_id":        d.DeviceID,
		"device_uuid":      d.DeviceUUID,
		"device_name":      d.DeviceName,
		"os":               d.OS,
		"os_version":       d.OSVersion,
		"app_version":      d.AppVersion,
		"user_id":          d.UserID,
		"access_code":      "",
		"access_code_set":  d.AccessCode != "" && !d.AccessCodeDisabled,
		"online":           state.Online,
		"logged_in":        d.LoggedIn && state.Online,
		"logged_in_intent": d.LoggedIn,
		"presence": gin.H{
			"heartbeat": state.Heartbeat,
			"ws_count":  state.WSCount,
		},
		"last_seen_at": d.LastSeenAt,
		"created_at":   d.CreatedAt,
		"updated_at":   d.UpdatedAt,
	}
	if !state.Online {
		out["offline_reason"] = state.OfflineReason()
	}
	if d.UserID != nil {
		out["user"] = d.User
	}
	return out
}

func (h *AdminDevicesHandler) Get(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	deviceID := c.Param("device_id")
	d, err := h.devices.GetByDeviceIDWithUser(c.Request.Context(), deviceID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
			return
		}
		ProblemInternal(c, "Device details unavailable")
		return
	}
	states, err := h.presence.ReadStates(c.Request.Context(), []string{deviceID})
	if err != nil {
		log.Printf("[AdminDevices] detail presence: %v", err)
		WriteProblem(c, http.StatusServiceUnavailable, "presence_unavailable", "Presence unavailable", "Retry device details later")
		return
	}
	out := deviceAdminJSON(d, states[deviceID])
	history := make([]models.ConnectionHistory, 0)
	err = h.db.WithContext(c.Request.Context()).
		Where("device_id = ?", deviceID).
		Order("created_at DESC, id DESC").
		Limit(50).
		Find(&history).Error
	out["history_available"] = err == nil
	if err != nil {
		log.Printf("[AdminDevices] detail history: %v", err)
		history = []models.ConnectionHistory{}
	}
	out["connection_history"] = history
	c.JSON(http.StatusOK, out)
}

func (h *AdminDevicesHandler) Delete(c *gin.Context) {
	deviceID := c.Param("device_id")
	if !h.deleteDevices(c, []string{deviceID}) {
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "device.delete", "device", deviceID, "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

func (h *AdminDevicesHandler) deleteDevices(c *gin.Context, ids []string) bool {
	rows, err := h.devices.DeleteAdmin(c.Request.Context(), ids)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
		} else {
			ProblemInternal(c, "Unable to delete devices")
		}
		return false
	}
	for _, d := range rows {
		if d.UserID != nil {
			h.bus.Publish(c.Request.Context(), service.Event{
				Type:     service.EventDeviceUnbound,
				UserID:   *d.UserID,
				DeviceID: d.DeviceID,
				Data:     map[string]interface{}{"device_id": d.DeviceID, "reason": "admin_delete"},
			})
		}
	}
	return true
}

// ForceUnbind handles POST /v1/admin/devices/:device_id/unbind.
func (h *AdminDevicesHandler) ForceUnbind(c *gin.Context) {
	deviceID := c.Param("device_id")
	prev, err := h.devices.AdminForceUnbind(c.Request.Context(), deviceID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	if prev != nil {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceOwnershipLost,
			UserID:   *prev,
			DeviceID: deviceID,
			Data:     map[string]interface{}{"device_id": deviceID, "reason": "admin_unbind"},
		})
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "device.unbind", "device", deviceID, "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// RotateSecret handles POST /v1/admin/devices/:device_id/secret:rotate.
func (h *AdminDevicesHandler) RotateSecret(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	deviceID := c.Param("device_id")
	plaintext, err := h.devices.RotateSecret(c.Request.Context(), deviceID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
		} else {
			ProblemInternal(c, "Device secret rotation failed")
		}
		return
	}
	// Publish the system-scope event so audit + webhook subscribers see
	// it; user-scope routing is intentionally absent (the host is
	// expected to discover the rotation via the next 401 from a
	// device-secret-protected endpoint and re-provision).
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventDeviceSecretRotated,
		DeviceID: deviceID,
		Data:     map[string]interface{}{"device_id": deviceID},
	})
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "device.secret.rotate", "device", deviceID, "", c.ClientIP())
	out := gin.H{"device_id": deviceID}
	if c.Query("redact") != "1" {
		out["device_secret"] = plaintext // Legacy one-time response only.
	}
	c.JSON(http.StatusOK, out)
}

// Batch handles POST /v1/admin/devices:batch (delete / assign-group / remove-group).
type adminDevicesBatchReq struct {
	IDs     []string `json:"ids" binding:"required"`
	Op      string   `json:"op"  binding:"required"`
	GroupID uint     `json:"group_id"`
}

var adminDeviceID = regexp.MustCompile("^[0-9]{9}$")

func validAdminDeviceIDs(ids []string) bool {
	if len(ids) == 0 || len(ids) > 1000 {
		return false
	}
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if !adminDeviceID.MatchString(id) || seen[id] {
			return false
		}
		seen[id] = true
	}
	return true
}

func (h *AdminDevicesHandler) Batch(c *gin.Context, groups *service.DeviceGroupService) {
	var req adminDevicesBatchReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if !validAdminDeviceIDs(req.IDs) {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "expected 1 to 1000 distinct nine-digit device IDs")
		return
	}
	switch req.Op {
	case "delete":
		if !h.deleteDevices(c, req.IDs) {
			return
		}
	case "assign_group", "remove_group":
		if req.GroupID == 0 {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "group_id required")
			return
		}
		update := groups.AddDevices
		if req.Op == "remove_group" {
			update = groups.RemoveDevices
		}
		if err := update(c.Request.Context(), req.GroupID, req.IDs); err != nil {
			if errors.Is(err, gorm.ErrRecordNotFound) {
				ProblemNotFound(c, ProblemCodeNotFound, "Group or device not found")
			} else {
				ProblemInternal(c, "Unable to update the device group")
			}
			return
		}
	default:
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "unknown op")
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "device.batch", "device", "", req.Op, c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// ListBindings handles GET /v1/admin/device-bindings — paged list of every
// active user↔device binding (user_devices rows with status=true), joined
// with the parent user and device for admin display. Cursor pagination on
// user_devices.id DESC.
func (h *AdminDevicesHandler) ListBindings(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	q := h.db.WithContext(c.Request.Context()).
		Model(&models.UserDevice{}).
		Where("status = ?", true)

	if p.Search != "" {
		like := "%" + p.Search + "%"
		q = q.Where(
			"device_id LIKE ? OR user_id IN (SELECT id FROM users WHERE username LIKE ? OR phone LIKE ? OR email LIKE ?)",
			like, like, like, like,
		)
	}
	if uid := c.Query("user_id"); uid != "" {
		q = q.Where("user_id = ?", uid)
	}
	if did := c.Query("device_id"); did != "" {
		q = q.Where("device_id = ?", did)
	}

	var total int64
	q.Session(&gorm.Session{}).Count(&total)

	if cur.OffsetID > 0 {
		q = q.Where("id < ?", cur.OffsetID)
	}

	var rows []models.UserDevice
	if err := q.Order("id DESC").
		Limit(p.Limit + 1).
		Preload("User").
		Find(&rows).Error; err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	next := ""
	if len(rows) > p.Limit {
		last := rows[p.Limit-1]
		next = EncodeCursor(CursorPayload{OffsetID: last.ID})
		rows = rows[:p.Limit]
	}

	// Enrich each binding with the device row so operators can see
	// device_name / online / logged_in without a separate lookup.
	deviceIDs := make([]string, 0, len(rows))
	for _, r := range rows {
		deviceIDs = append(deviceIDs, r.DeviceID)
	}
	var devs []models.Device
	if len(deviceIDs) > 0 {
		h.db.WithContext(c.Request.Context()).
			Where("device_id IN ?", deviceIDs).
			Find(&devs)
	}
	deviceByID := make(map[string]*models.Device, len(devs))
	for i := range devs {
		deviceByID[devs[i].DeviceID] = &devs[i]
	}
	states, err := h.presence.ReadStates(c.Request.Context(), deviceIDs)
	if err != nil {
		ProblemUnavailable(c, ProblemCodePresenceUnavailable)
		return
	}

	items := make([]gin.H, 0, len(rows))
	for _, r := range rows {
		d := deviceByID[r.DeviceID]
		entry := gin.H{
			"id":              r.ID,
			"user_id":         r.UserID,
			"user":            r.User,
			"device_id":       r.DeviceID,
			"remark":          r.Remark,
			"first_bound_at":  r.FirstBoundAt,
			"last_connect_at": r.LastConnectAt,
			"connect_count":   r.ConnectCount,
			"created_at":      r.CreatedAt,
			"updated_at":      r.UpdatedAt,
		}
		if d != nil {
			state := states[d.DeviceID]
			entry["device"] = gin.H{
				"device_name":      d.DeviceName,
				"os":               d.OS,
				"os_version":       d.OSVersion,
				"app_version":      d.AppVersion,
				"online":           state.Online,
				"logged_in":        d.LoggedIn && state.Online,
				"logged_in_intent": d.LoggedIn,
				"presence": gin.H{
					"heartbeat": state.Heartbeat,
					"ws_count":  state.WSCount,
				},
				"last_seen_at": d.LastSeenAt,
			}
			if !state.Online {
				entry["device"].(gin.H)["offline_reason"] = state.OfflineReason()
			}
		}
		items = append(items, entry)
	}
	c.JSON(http.StatusOK, NewCursorPage(items, next, total))
}
