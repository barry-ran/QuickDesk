package handler

import (
	"context"
	"net/http"
	"runtime"
	"strings"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"github.com/shirou/gopsutil/v3/cpu"
	"github.com/shirou/gopsutil/v3/mem"
	"gorm.io/gorm"
)

// AdminStatsHandler exposes read-only observability endpoints used by the
// admin web dashboard. All of these are simple aggregate SQL queries on
// the operational tables 鈥?no WS / event subscription.
type AdminStatsHandler struct {
	devices   *service.DeviceService
	presence  *service.PresenceService
	metrics   *service.MetricsService
	startedAt time.Time
	db        *gorm.DB
}

func NewAdminStatsHandler(d *service.DeviceService, p *service.PresenceService, m *service.MetricsService, db *gorm.DB) *AdminStatsHandler {
	return &AdminStatsHandler{devices: d, presence: p, metrics: m, startedAt: time.Now().UTC(), db: db}
}

// GetStats handles GET /v1/admin/stats 鈥?the top-line numbers on the
// landing page: total users, total devices, online devices, new today.
func (h *AdminStatsHandler) GetStats(c *gin.Context) {
	ctx := c.Request.Context()
	startToday := time.Now().UTC().Truncate(24 * time.Hour)
	var users struct {
		Total    int64
		NewToday int64
	}
	if err := h.db.WithContext(ctx).Model(&models.User{}).
		Select("COUNT(*) AS total, COUNT(*) FILTER (WHERE created_at >= ?) AS new_today", startToday).
		Find(&users).Error; err != nil {
		ProblemInternal(c, "User counts unavailable")
		return
	}
	devicesNew, err := h.devices.CountSince(ctx, startToday)
	if err != nil {
		ProblemInternal(c, "New device count unavailable")
		return
	}
	todayActiveUsers, err := h.countActiveUsersSince(ctx, startToday)
	if err != nil {
		ProblemInternal(c, "Activity counts unavailable")
		return
	}
	// The same device set backs both counts. Do not turn an unavailable
	// presence store into a plausible but false report of zero online hosts.
	var ids []string
	if err := h.db.WithContext(ctx).Model(&models.Device{}).Pluck("device_id", &ids).Error; err != nil {
		ProblemInternal(c, "Device counts unavailable")
		return
	}
	states, err := h.presence.ReadStates(ctx, ids)
	if err != nil {
		WriteProblem(c, http.StatusServiceUnavailable, "PRESENCE_UNAVAILABLE", "Device presence unavailable", "Retry later")
		return
	}
	onlineCount := 0
	for _, state := range states {
		if state.Online {
			onlineCount++
		}
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{
		"users_total":        users.Total,
		"devices_total":      len(ids),
		"devices_online":     onlineCount,
		"users_new_today":    users.NewToday,
		"devices_new_today":  devicesNew,
		"today_active_users": todayActiveUsers,
	})
}

func (h *AdminStatsHandler) countActiveUsersSince(ctx context.Context, since time.Time) (int64, error) {
	var n int64
	err := h.db.WithContext(ctx).
		Model(&models.ConnectionHistory{}).
		Where("created_at >= ?", since).
		Distinct("user_id").
		Count(&n).Error
	return n, err
}

// GetSystemStatus handles GET /v1/admin/system/status.
func (h *AdminStatsHandler) GetSystemStatus(c *gin.Context) {
	// A missing OS counter is not a zero measurement. The remaining
	// runtime counters are still useful on restricted or container hosts.
	status := gin.H{
		"uptime_seconds": time.Since(h.startedAt).Seconds(),
		"go_version":     runtime.Version(),
		"num_goroutines": runtime.NumGoroutine(),
		"mem_used":       nil,
		"mem_total":      nil,
		"cpu_percent":    nil,
	}
	if vm, err := mem.VirtualMemoryWithContext(c.Request.Context()); err == nil && vm != nil && vm.Total > 0 {
		status["mem_used"] = vm.Used
		status["mem_total"] = vm.Total
	}
	if sample, err := cpu.PercentWithContext(c.Request.Context(), 0, false); err == nil && len(sample) > 0 {
		status["cpu_percent"] = sample[0]
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, status)
}

// GetActivity handles GET /v1/admin/activity — a paged feed of connection
// history entries for dashboards.
func (h *AdminStatsHandler) GetActivity(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	// Keep the upper bound and UTC date stable while an administrator pages
	// through a busy feed. Older cursors containing only an ID still work.
	until := time.Now().UTC()
	if cur.OffsetAt != "" {
		cutoff, err := time.Parse(time.RFC3339Nano, cur.OffsetAt)
		if err != nil || cutoff.After(until) {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid activity cursor")
			return
		}
		until = cutoff.UTC()
	}
	q := h.db.WithContext(c.Request.Context()).Model(&models.ConnectionHistory{}).
		Where("created_at <= ?", until)
	switch dateRange := c.Query("date_range"); dateRange {
	case "", "all":
	case "today", "7days", "30days":
		days := map[string]int{"today": 1, "7days": 7, "30days": 30}[dateRange]
		q = q.Where("created_at >= ?", until.Truncate(24*time.Hour).AddDate(0, 0, 1-days))
	default:
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid date_range")
		return
	}
	switch status := c.Query("status"); status {
	case "":
	case "success", "failed", "timeout":
		q = q.Where("status = ?", status)
	default:
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid activity status")
		return
	}
	if id := strings.TrimSpace(c.Query("device_id")); id != "" {
		if len(id) > 9 || strings.Trim(id, "0123456789") != "" {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, "Device ID must contain up to nine digits")
			return
		}
		if len(id) == 9 {
			q = q.Where("device_id = ?", id)
		} else {
			q = q.Where("device_id LIKE ?", "%"+id+"%")
		}
	}
	var total int64
	if err := q.Session(&gorm.Session{}).Count(&total).Error; err != nil {
		ProblemInternal(c, "Activity totals unavailable")
		return
	}
	if cur.OffsetID > 0 {
		q = q.Where("id < ?", cur.OffsetID)
	}
	var rows []models.ConnectionHistory
	if err := q.Order("id DESC").Limit(p.Limit + 1).Find(&rows).Error; err != nil {
		ProblemInternal(c, "Activity unavailable")
		return
	}
	next := ""
	if len(rows) > p.Limit {
		last := rows[p.Limit-1]
		next = EncodeCursor(CursorPayload{OffsetID: last.ID, OffsetAt: until.Format(time.RFC3339Nano)})
		rows = rows[:p.Limit]
	}
	c.JSON(http.StatusOK, NewCursorPage(rows, next, total))
}

type trendPoint struct {
	Day   time.Time `json:"day"`
	Count int64     `json:"count"`
}

type trendPeriod struct {
	interval string
	count    int
	step     time.Duration
	start    time.Time
	end      time.Time
}

func newTrendPeriod(span string, now time.Time) trendPeriod {
	p := trendPeriod{interval: "day", count: 7, step: 24 * time.Hour, end: now.UTC()}
	switch span {
	case "24h":
		p.interval, p.count, p.step = "hour", 24, time.Hour
	case "30d":
		p.count = 30
	}
	p.start = p.end.Truncate(p.step).Add(-time.Duration(p.count-1) * p.step)
	return p
}

func (p trendPeriod) series(db *gorm.DB, model any) ([]trendPoint, error) {
	// created_at is timestamptz. Normalize before and after truncation so
	// neither the database session timezone nor a DST transition shifts bins.
	// The range predicate stays on the unmodified indexed timestamp column.
	var rows []trendPoint
	err := db.Model(model).
		Select("date_trunc(?, created_at AT TIME ZONE 'UTC') AT TIME ZONE 'UTC' AS day, COUNT(*) AS count", p.interval).
		Where("created_at >= ? AND created_at <= ?", p.start, p.end).
		Group("day").
		Order("day ASC").
		Find(&rows).Error
	if err != nil {
		return nil, err
	}
	result := make([]trendPoint, p.count)
	for i := range result {
		result[i].Day = p.start.Add(time.Duration(i) * p.step)
	}
	for _, row := range rows {
		if row.Day.Before(p.start) || row.Day.After(p.end) {
			continue
		}
		index := int(row.Day.Sub(p.start) / p.step)
		result[index].Count = row.Count
	}
	return result, nil
}

// GetTrends preserves the day/count response shape, including hourly UTC
// timestamps for 24h, with matching zero-filled bins across all series.
func (h *AdminStatsHandler) GetTrends(c *gin.Context) {
	period := newTrendPeriod(c.Query("range"), time.Now())
	db := h.db.WithContext(c.Request.Context())
	result := gin.H{"interval": period.interval}
	for _, source := range []struct {
		name  string
		model any
	}{
		{"users", &models.User{}},
		{"devices", &models.Device{}},
		{"connections", &models.ConnectionHistory{}},
	} {
		points, err := period.series(db, source.model)
		if err != nil {
			ProblemInternal(c, "Trend counts unavailable")
			return
		}
		result[source.name] = points
	}
	c.JSON(http.StatusOK, result)
}

// GetConnections reports process-local socket counts, not successful remote
// sessions. Keep current_connections as an alias for older dashboards.
func (h *AdminStatsHandler) GetConnections(c *gin.Context) {
	metrics := h.metrics.Snapshot()
	startToday := time.Now().UTC().Truncate(24 * time.Hour)
	todayConnections, err := countSince(c.Request.Context(), h.db, &models.ConnectionHistory{}, startToday)
	if err != nil {
		ProblemInternal(c, "Connection totals unavailable")
		return
	}
	result := gin.H{
		"current_connections":   metrics.WebSocketConnections,
		"today_connections":     todayConnections,
		"websocket_connections": metrics.WebSocketConnections,
		"signal_hosts":          metrics.SignalHosts,
		"signal_clients":        metrics.SignalClients,
		"event_streams":         metrics.EventStreams,
		"api_requests_today":    metrics.APIRequestsToday,
		"api_window":            metrics.APIWindow,
	}
	c.Header("Cache-Control", "no-store")
	if c.Query("summary") == "1" {
		c.JSON(http.StatusOK, result)
		return
	}
	var devs []models.Device
	if err := h.db.WithContext(c.Request.Context()).
		Select("device_id", "device_name", "user_id", "last_seen_at").Find(&devs).Error; err != nil {
		ProblemInternal(c, "Online devices unavailable")
		return
	}
	ids := make([]string, 0, len(devs))
	for _, d := range devs {
		ids = append(ids, d.DeviceID)
	}
	states, err := h.presence.ReadStates(c.Request.Context(), ids)
	if err != nil {
		WriteProblem(c, http.StatusServiceUnavailable, "PRESENCE_UNAVAILABLE", "Device presence unavailable", "Retry later")
		return
	}
	items := make([]gin.H, 0)
	for i := range devs {
		if !states[devs[i].DeviceID].Online {
			continue
		}
		items = append(items, gin.H{
			"device_id":    devs[i].DeviceID,
			"device_name":  devs[i].DeviceName,
			"user_id":      devs[i].UserID,
			"last_seen_at": devs[i].LastSeenAt,
		})
	}
	result["items"] = items
	c.JSON(http.StatusOK, result)
}

// countSince is a tiny helper so we don't repeat the same pattern for
// several models.
func countSince(ctx context.Context, db *gorm.DB, model interface{}, since time.Time) (int64, error) {
	var n int64
	err := db.WithContext(ctx).Model(model).Where("created_at >= ?", since).Count(&n).Error
	return n, err
}
