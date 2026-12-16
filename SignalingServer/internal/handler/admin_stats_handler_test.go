package handler

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

// Exercise the actual PostgreSQL dialect and query bindings without a server.
// This read-only fixture cannot open an external connection.
type statsQuery func(string, []driver.NamedValue) (driver.Rows, error)

func (q statsQuery) Connect(context.Context) (driver.Conn, error) {
	return statsConnection{query: q}, nil
}
func (statsQuery) Driver() driver.Driver { return nil }

type statsConnection struct{ query statsQuery }

func (c statsConnection) QueryContext(_ context.Context, sql string, args []driver.NamedValue) (driver.Rows, error) {
	return c.query(sql, args)
}
func (statsConnection) Begin() (driver.Tx, error) { return nil, errors.New("unexpected transaction") }
func (statsConnection) Prepare(string) (driver.Stmt, error) {
	return nil, errors.New("unexpected prepare")
}
func (statsConnection) Close() error { return nil }

type statsRows struct {
	columns []string
	values  [][]driver.Value
}

func (r *statsRows) Columns() []string { return r.columns }
func (r *statsRows) Close() error      { return nil }
func (r *statsRows) Next(dest []driver.Value) error {
	if len(r.values) == 0 {
		return io.EOF
	}
	copy(dest, r.values[0])
	r.values = r.values[1:]
	return nil
}
func statsDB(t *testing.T, query statsQuery) *gorm.DB {
	t.Helper()
	db := sql.OpenDB(query)
	t.Cleanup(func() { db.Close() })
	g, err := gorm.Open(postgres.New(postgres.Config{Conn: db}), &gorm.Config{DisableAutomaticPing: true})
	if err != nil {
		t.Fatal(err)
	}
	return g
}

func TestDashboardUsesOneDeviceSetAndDoesNotReportOutagesAsZeros(t *testing.T) {
	var failDB bool
	db := statsDB(t, func(query string, args []driver.NamedValue) (driver.Rows, error) {
		if failDB {
			return nil, errors.New("database fixture unavailable")
		}
		switch {
		case strings.Contains(query, `FROM "users"`):
			return &statsRows{[]string{"total", "new_today"}, [][]driver.Value{{int64(9), int64(2)}}}, nil
		case strings.Contains(query, `SELECT "device_id" FROM "devices"`):
			return &statsRows{[]string{"device_id"}, [][]driver.Value{{"123"}, {"456"}}}, nil
		case strings.Contains(query, `FROM "connection_histories"`), strings.Contains(query, `FROM "devices"`):
			return &statsRows{[]string{"count"}, [][]driver.Value{{int64(1)}}}, nil
		}
		t.Fatalf("unexpected dashboard query %s", query)
		return nil, nil
	})
	kv := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: kv.Addr()})
	defer client.Close()
	ctx := context.Background()
	presence := service.NewPresenceService(client, "instance")
	for _, id := range []string{"123", "456"} {
		if err := presence.Heartbeat(ctx, id); err != nil {
			t.Fatal(err)
		}
	}
	if err := presence.MarkWSConnected(ctx, "123"); err != nil {
		t.Fatal(err)
	}
	devices := service.NewDeviceService(repository.NewDeviceRepository(db), nil)
	h := NewAdminStatsHandler(devices, presence, service.NewMetricsService(), db)
	router := gin.New()
	router.GET("/stats", h.GetStats)
	call := func(status int) map[string]any {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest("GET", "/stats", nil))
		var data map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &data); err != nil || w.Code != status {
			t.Fatalf("stats status %d, expected %d (%v)", w.Code, status, err)
		}
		return data
	}
	data := call(200)
	if data["devices_total"] != float64(2) || data["devices_online"] != float64(1) || data["users_total"] != float64(9) || data["users_new_today"] != float64(2) {
		t.Fatalf("wrong stats: %+v", data)
	}
	if err := client.Set(ctx, "qd:presence:device:123:ws_instances", "invalid", time.Minute).Err(); err != nil {
		t.Fatal(err)
	}
	call(503)
	failDB = true
	call(500)
}

func TestTrendsAlignUTCDaysAndHours(t *testing.T) {
	now := time.Date(2024, 3, 1, 8, 17, 55, 0, time.FixedZone("east", 8*3600))
	for _, tc := range []struct {
		span, unit, expected string
		count                int
	}{
		{"24h", "hour", "2024-02-29T01:00:00Z", 24},
		{"7d", "day", "2024-02-24T00:00:00Z", 7},
		{"30d", "day", "2024-02-01T00:00:00Z", 30},
		{"", "day", "2024-02-24T00:00:00Z", 7},
	} {
		t.Run(tc.span, func(t *testing.T) {
			p := newTrendPeriod(tc.span, now)
			if p.start.Format(time.RFC3339) != tc.expected || p.interval != tc.unit || p.count != tc.count {
				t.Fatalf("incorrect UTC boundary %+v", p)
			}
			db := statsDB(t, func(query string, args []driver.NamedValue) (driver.Rows, error) {
				if !strings.Contains(query, `date_trunc($1, created_at AT TIME ZONE 'UTC') AT TIME ZONE 'UTC' AS day`) ||
					!strings.Contains(query, `WHERE created_at >= $2 AND created_at <= $3 GROUP BY "day" ORDER BY day ASC`) ||
					len(args) != 3 || args[0].Value != tc.unit || args[1].Value != p.start || args[2].Value != now.UTC() {
					t.Fatalf("unexpected trend SQL: %s args=%+v", query, args)
				}
				return &statsRows{[]string{"day", "count"}, [][]driver.Value{
					{p.start.In(now.Location()), int64(7)},
					{now.UTC().Truncate(p.step), int64(9)},
				}}, nil
			})
			rows, err := p.series(db, &models.Device{})
			if err != nil || len(rows) != tc.count || rows[0].Count != 7 || rows[1].Count != 0 || rows[len(rows)-1].Count != 9 {
				t.Fatalf("sparse series not aligned: %+v (%v)", rows, err)
			}
			for i, point := range rows {
				if point.Day != p.start.Add(time.Duration(i)*p.step) {
					t.Fatal("misaligned series")
				}
			}
		})
	}
}

func TestTrendsReturnMatchingLegacySeries(t *testing.T) {
	db := statsDB(t, func(query string, args []driver.NamedValue) (driver.Rows, error) {
		return &statsRows{columns: []string{"day", "count"}}, nil
	})
	h := NewAdminStatsHandler(nil, nil, nil, db)
	router := gin.New()
	router.GET("/trends", h.GetTrends)
	w := httptest.NewRecorder()
	router.ServeHTTP(w, httptest.NewRequest("GET", "/trends?range=24h", nil))
	var response struct {
		Interval                    string
		Users, Devices, Connections []struct {
			Day   string
			Count int64
		}
	}
	if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil || w.Code != 200 || response.Interval != "hour" || len(response.Users) != 24 ||
		len(response.Devices) != 24 || len(response.Connections) != 24 {
		t.Fatalf("incomplete trend response: %s (%v)", w.Body.String(), err)
	}
	for i, value := range response.Users {
		if _, err := time.Parse(time.RFC3339, value.Day); err != nil || response.Devices[i] != value || response.Connections[i] != value {
			t.Fatalf("inconsistent legacy values at %d: %+v", i, value)
		}
	}
}

func TestConnectionsSummaryOmitsDeviceEnumerationAndAdminPolling(t *testing.T) {
	deviceQueries := 0
	db := statsDB(t, func(sql string, args []driver.NamedValue) (driver.Rows, error) {
		if strings.Contains(sql, `FROM "connection_histories"`) && len(args) == 1 {
			return &statsRows{[]string{"count"}, [][]driver.Value{{int64(14)}}}, nil
		}
		if !strings.Contains(sql, `FROM "devices"`) || strings.Contains(sql, "access_code") {
			t.Fatalf("unexpected SQL: %s", sql)
		}
		deviceQueries++
		return &statsRows{[]string{"device_id", "device_name", "user_id", "last_seen_at"},
			[][]driver.Value{{"123", "test", int64(2), time.Now()}}}, nil
	})
	kv := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: kv.Addr()})
	defer client.Close()
	presence := service.NewPresenceService(client, "local")
	if err := presence.Heartbeat(context.Background(), "123"); err != nil {
		t.Fatal(err)
	}
	if err := presence.MarkWSConnected(context.Background(), "123"); err != nil {
		t.Fatal(err)
	}
	metrics := service.NewMetricsService()
	metrics.MarkSignalConnected(service.SignalRoleHost, "123", "")
	metrics.MarkSignalConnected(service.SignalRoleClient, "123", "test")
	metrics.MarkEventConnected(8)
	h := NewAdminStatsHandler(nil, presence, metrics, db)
	router := gin.New()
	router.Use(middleware.LoggerMiddleware(metrics))
	router.GET("/v1/admin/connections", h.GetConnections)
	router.GET("/v1/features", func(c *gin.Context) { c.Status(http.StatusOK) })
	router.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/v1/features", nil))
	for i, query := range []string{"?summary=1", "?summary=1", ""} {
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest("GET", "/v1/admin/connections"+query, nil))
		var response struct {
			service.MetricsSnapshot
			Current int              `json:"current_connections"`
			Today   int              `json:"today_connections"`
			Items   []map[string]any `json:"items"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil || w.Code != 200 {
			t.Fatalf("status=%d error=%v", w.Code, err)
		}
		if response.Current != 3 || response.WebSocketConnections != 3 || response.Today != 14 ||
			response.APIWindow.Requests != 1 || response.APIRequestsToday != int64(i+1) {
			t.Fatalf("summary mismatch: %s", w.Body.String())
		}
		if query != "" && (deviceQueries != 0 || response.Items != nil) {
			t.Fatal("summary enumerated devices")
		}
		if query == "" && (deviceQueries != 1 || len(response.Items) != 1 || response.Items[0]["device_id"] != "123") {
			t.Fatal("legacy response missing device detail")
		}
	}
}

func TestActivityFiltersCountBeforeCursorAndKeepUTCBoundary(t *testing.T) {
	var cutoff time.Time
	var queries int
	db := statsDB(t, func(query string, args []driver.NamedValue) (driver.Rows, error) {
		queries++
		if !strings.Contains(query, "created_at <= $1 AND created_at >= $2 AND status = $3 AND device_id LIKE $4") ||
			len(args) < 4 || args[2].Value != "timeout" || args[3].Value != "%345%" {
			t.Fatalf("unexpected activity filter %s %#v", query, args)
		}
		if cutoff.IsZero() {
			cutoff = args[0].Value.(time.Time)
		}
		if args[0].Value != cutoff || args[1].Value != cutoff.Truncate(24*time.Hour).AddDate(0, 0, -6) {
			t.Fatalf("time range shifted: %+v", args)
		}
		if strings.Contains(query, "count(*)") {
			if strings.Contains(query, "id <") || len(args) != 4 {
				t.Fatal("cursor affected total")
			}
			return &statsRows{[]string{"count"}, [][]driver.Value{{int64(3)}}}, nil
		}
		if !strings.Contains(query, "ORDER BY id DESC LIMIT") {
			t.Fatalf("unexpected paging SQL: %s", query)
		}
		result := &statsRows{columns: []string{"id"}}
		if queries == 2 {
			result.values = [][]driver.Value{{int64(25)}, {int64(20)}, {int64(12)}}
		} else {
			if !strings.Contains(query, "id < $5") || len(args) < 5 || args[4].Value != int64(20) {
				t.Fatalf("wrong cursor value in %s, args=%+v", query, args)
			}
			result.values = [][]driver.Value{{int64(12)}}
		}
		return result, nil
	})
	h := NewAdminStatsHandler(nil, nil, nil, db)
	router := gin.New()
	router.GET("/activity", h.GetActivity)
	cursor := ""
	for i, size := range []int{2, 1} {
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest("GET", "/activity?date_range=7days&status=timeout&device_id=345&limit=2&cursor="+cursor, nil))
		var page struct {
			Items []struct {
				ID int `json:"id"`
			} `json:"items"`
			Next  string `json:"next_cursor"`
			Total int    `json:"total"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil || w.Code != 200 || page.Total != 3 || len(page.Items) != size {
			t.Fatalf("invalid page: %s (%v)", w.Body.String(), err)
		}
		cursor = page.Next
		if i == 0 && cursor == "" || i == 1 && (cursor != "" || page.Items[0].ID != 12) {
			t.Fatal("bad cursor or rows")
		}
	}
	if queries != 4 {
		t.Fatalf("query count=%d", queries)
	}
}

func TestActivityExactMatchAndInvalidFilters(t *testing.T) {
	queries := 0
	db := statsDB(t, func(query string, args []driver.NamedValue) (driver.Rows, error) {
		queries++
		if !strings.Contains(query, "device_id = $2") || len(args) < 2 || args[1].Value != "123456789" {
			t.Fatalf("full device ID not bound exactly: %s %#v", query, args)
		}
		if strings.Contains(query, "count(*)") {
			return &statsRows{[]string{"count"}, [][]driver.Value{{int64(0)}}}, nil
		}
		return &statsRows{columns: []string{"id"}}, nil
	})
	h := NewAdminStatsHandler(nil, nil, nil, db)
	router := gin.New()
	router.GET("/activity", h.GetActivity)
	for _, query := range []string{"date_range=year", "status=invalid", "device_id=%25", "device_id=1234567890", "cursor=bad", "cursor=" + EncodeCursor(CursorPayload{OffsetAt: "bad"})} {
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest("GET", "/activity?"+query, nil))
		if w.Code != 400 {
			t.Fatalf("accepted invalid filter %s", query)
		}
	}
	if queries != 0 {
		t.Fatal("invalid filters reached the database")
	}
	w := httptest.NewRecorder()
	router.ServeHTTP(w, httptest.NewRequest("GET", "/activity?date_range=all&device_id=123456789", nil))
	if w.Code != 200 || queries != 2 || !strings.Contains(w.Body.String(), `"items":[]`) || !strings.Contains(w.Body.String(), `"total":0`) {
		t.Fatalf("bad empty page: %s", w.Body.String())
	}
}
