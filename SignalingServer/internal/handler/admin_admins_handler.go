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

// AdminAdminsHandler serves /v1/admin/admins/* — CRUD over admin user
// accounts themselves. 2FA lives in AdminTOTPHandler.
type AdminAdminsHandler struct {
	admins *service.AdminUserService
	tokens *service.TokenService
	audit  *service.AuditService
}

func NewAdminAdminsHandler(admins *service.AdminUserService, tokens *service.TokenService, audit *service.AuditService) *AdminAdminsHandler {
	return &AdminAdminsHandler{admins: admins, tokens: tokens, audit: audit}
}

func (h *AdminAdminsHandler) List(c *gin.Context) {
	users, err := h.admins.GetAllAdminUsers(c.Request.Context())
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	items := make([]models.AdminUserResponse, 0, len(users))
	for _, u := range users {
		items = append(items, u.ToResponse())
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"items": items, "current_admin_id": middleware.MustAdminID(c)})
}

func (h *AdminAdminsHandler) manage(c *gin.Context, change func(*service.AdminAccounts) error) bool {
	err := h.admins.Manage(c.Request.Context(), middleware.MustAdminID(c), change)
	switch {
	case err == nil:
		return true
	case errors.Is(err, service.ErrAdminForbidden):
		ProblemForbidden(c, ProblemCodeForbidden, "Super administrator access is required")
	case errors.Is(err, service.ErrLastSuperAdmin):
		ProblemConflict(c, "LAST_SUPER_ADMIN", "One enabled super administrator must remain")
	case errors.Is(err, service.ErrAdminConflict), errors.Is(err, gorm.ErrDuplicatedKey):
		ProblemConflict(c, ProblemCodeConflict, "Username is already in use")
	case errors.Is(err, service.ErrAdminInput):
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid administrator name or password length")
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeNotFound, "Admin not found")
	default:
		ProblemInternal(c, "Administrator update unavailable")
	}
	return false
}

func (h *AdminAdminsHandler) Create(c *gin.Context) {
	var req models.CreateAdminUserRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	var u *models.AdminUser
	if !h.manage(c, func(accounts *service.AdminAccounts) error {
		var err error
		u, err = accounts.CreateAdminUser(c.Request.Context(), &req)
		return err
	}) {
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "admin.create", "admin_user", formatUint(u.ID), "", c.ClientIP())
	c.JSON(http.StatusCreated, u.ToResponse())
}

func (h *AdminAdminsHandler) Get(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	u, err := h.admins.GetAdminUserByID(c.Request.Context(), uint(id))
	if err != nil {
		ProblemNotFound(c, ProblemCodeNotFound, "Admin not found")
		return
	}
	c.JSON(http.StatusOK, u.ToResponse())
}

func (h *AdminAdminsHandler) Patch(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	var req models.UpdateAdminUserRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	var u *models.AdminUser
	ctx := c.Request.Context()
	if !h.manage(c, func(accounts *service.AdminAccounts) error {
		var revoke bool
		var err error
		u, revoke, err = accounts.UpdateAdminUser(ctx, uint(id), &req)
		if err != nil {
			return err
		}
		if revoke {
			return h.tokens.RevokeAllForSubjectChecked(ctx, service.ScopeAdmin, u.ID)
		}
		return nil
	}) {
		return
	}
	if req.Password != "" {
		h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "admin.password.reset", "admin_user", formatUint(u.ID), "", c.ClientIP())
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "admin.update", "admin_user", formatUint(u.ID), "", c.ClientIP())
	c.JSON(http.StatusOK, u.ToResponse())
}

func (h *AdminAdminsHandler) Delete(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 32)
	if err != nil || id == 0 {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "invalid id")
		return
	}
	ctx := c.Request.Context()
	if !h.manage(c, func(accounts *service.AdminAccounts) error {
		if err := accounts.DeleteAdminUser(ctx, uint(id)); err != nil {
			return err
		}
		return h.tokens.RevokeAllForSubjectChecked(ctx, service.ScopeAdmin, uint(id))
	}) {
		return
	}
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), "", "admin.delete", "admin_user", c.Param("id"), "", c.ClientIP())
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}
