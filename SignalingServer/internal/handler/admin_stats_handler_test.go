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
