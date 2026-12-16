package handler

import (
	"errors"
	"net/http"
	"strconv"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// AdminGroupsHandler serves /v1/admin/groups/*.
type AdminGroupsHandler struct {
	groups *service.DeviceGroupService
	audit  *service.AuditService
}

func NewAdminGroupsHandler(g *service.DeviceGroupService, a *service.AuditService) *AdminGroupsHandler {
	return &AdminGroupsHandler{groups: g, audit: a}
}

func (h *AdminGroupsHandler) List(c *gin.Context) {
	items, err := h.groups.ListWithCounts(c.Request.Context())
	if err != nil {
		ProblemInternal(c, "Could not load device groups")
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func groupProblem(c *gin.Context, err error) {
	var sqlState interface{ SQLState() string }
	switch {
	case errors.Is(err, service.ErrGroupName):
		ProblemBadRequest(c, "GROUP_NAME_REQUIRED", "Group name is required")
	case errors.Is(err, service.ErrGroupLength):
		ProblemBadRequest(c, "GROUP_FIELD_LENGTH", "Invalid field length")
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeNotFound, "Group not found")
	case errors.Is(err, gorm.ErrDuplicatedKey) || errors.As(err, &sqlState) && sqlState.SQLState() == "23505":
		ProblemConflict(c, "GROUP_NAME_EXISTS", "Group name is already in use")
	default:
		ProblemInternal(c, "Could not update the device group")
	}
}

type groupReq struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Color       string `json:"color"`
}

func (h *AdminGroupsHandler) Create(c *gin.Context) {
	var req groupReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	g := &models.DeviceGroup{Name: req.Name, Description: req.Description, Color: req.Color}
	if err := h.groups.Create(c.Request.Context(), g); err != nil {
		groupProblem(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "group.create", "group", strconv.FormatUint(uint64(g.ID), 10), "", c.ClientIP())
	c.JSON(http.StatusCreated, g)
}

func (h *AdminGroupsHandler) Patch(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var changes service.GroupChanges
	if err := c.ShouldBindJSON(&changes); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid group input")
		return
	}
	g, err := h.groups.Patch(c.Request.Context(), uint(id), changes)
	if err != nil {
		groupProblem(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "group.update", "group", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, g)
}

func (h *AdminGroupsHandler) Delete(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	if err := h.groups.Delete(c.Request.Context(), uint(id)); err != nil {
		groupProblem(c, err)
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "group.delete", "group", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

type groupDevicesReq struct {
	DeviceIDs []string `json:"device_ids" binding:"required"`
}

func (h *AdminGroupsHandler) AddDevices(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var req groupDevicesReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if err := h.groups.AddDevices(c.Request.Context(), uint(id), req.DeviceIDs); err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

func (h *AdminGroupsHandler) RemoveDevices(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var req groupDevicesReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if err := h.groups.RemoveDevices(c.Request.Context(), uint(id), req.DeviceIDs); err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

func (h *AdminGroupsHandler) ListDevices(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	devs, err := h.groups.GetDeviceIDs(c.Request.Context(), uint(id))
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": devs})
}
