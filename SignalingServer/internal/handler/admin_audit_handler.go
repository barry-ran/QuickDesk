package handler

import (
	"errors"
	"net/http"
	"strings"

	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

// AdminAuditHandler serves GET /v1/admin/audit-logs.
type AdminAuditHandler struct {
	audit *service.AuditService
}

func NewAdminAuditHandler(a *service.AuditService) *AdminAuditHandler {
	return &AdminAuditHandler{audit: a}
}

func auditQuery(c *gin.Context) service.AuditListParams {
	return service.AuditListParams{
		Action: strings.TrimSpace(c.Query("action")), AdminUsername: strings.TrimSpace(c.Query("admin")),
		DateFrom: c.Query("date_from"), DateTo: c.Query("date_to"), DateBefore: c.Query("date_before"),
	}
}

func auditProblem(c *gin.Context, err error) {
	switch {
	case errors.Is(err, service.ErrAuditRange):
		ProblemBadRequest(c, "AUDIT_RANGE_INVALID", "Invalid audit date range")
	case errors.Is(err, service.ErrAuditLimit):
		ProblemBadRequest(c, "AUDIT_EXPORT_TOO_LARGE", "Too many records to export, narrow the filters")
	default:
		ProblemInternal(c, "Could not load the audit log")
	}
}

func (h *AdminAuditHandler) List(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	params := auditQuery(c)
	params.AfterID = cur.OffsetID
	params.Limit = p.Limit + 1
	logs, total, err := h.audit.List(c.Request.Context(), params)
	if err != nil {
		auditProblem(c, err)
		return
	}
	next := ""
	if len(logs) > p.Limit {
		last := logs[p.Limit-1]
		next = EncodeCursor(CursorPayload{OffsetID: last.ID})
		logs = logs[:p.Limit]
	}
	c.JSON(http.StatusOK, NewCursorPage(logs, next, total))
}
