package middleware

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

func TestLoggerMeasuresOnlyMatchedApplicationHTTP(t *testing.T) {
	m := service.NewMetricsService()
	router := gin.New()
	router.Use(LoggerMiddleware(m), gin.RecoveryWithWriter(io.Discard))
	ok := func(c *gin.Context) { c.Status(http.StatusOK) }
	router.GET("/v1/admin/connections", ok)
	router.GET("/v1/admin/stats", ok)
	router.GET("/v1/realtime/signal", ok)
	router.GET("/v1/me/devices/:device_id", ok)
	router.OPTIONS("/v1/me/devices/:device_id", ok)
	router.GET("/v1/me/forbidden", func(c *gin.Context) { c.AbortWithStatus(http.StatusForbidden) })
	router.GET("/v1/me/failure", func(*gin.Context) { panic("test") })
	for _, request := range []struct {
		method string
		path   string
		status int
	}{
		{"GET", "/v1/admin/connections?summary=1", 200},
		{"GET", "/v1/admin/stats", 200},
		{"GET", "/v1/realtime/signal", 200},
		{"GET", "/v1/not-a-route", 404},
		{"OPTIONS", "/v1/me/devices/123", 200},
		{"GET", "/v1/me/devices/123?token=test-secret", 200},
		{"GET", "/v1/me/devices/456", 200},
		{"GET", "/v1/me/forbidden", 403},
		{"GET", "/v1/me/failure", 500},
	} {
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(request.method, request.path, nil))
		if w.Code != request.status {
			t.Fatalf("%s: status %d", request.path, w.Code)
		}
	}
	s := m.Snapshot()
	w := s.APIWindow
	if s.APIRequestsToday != 9 || w.Requests != 4 || w.Failed != 2 || w.ServerErrorRate != 25 || len(w.Endpoints) != 3 {
		t.Fatalf("unexpected metrics: %+v", s)
	}
	if w.Endpoints[0].Path != "/v1/me/devices/:device_id" || w.Endpoints[0].Requests != 2 {
		t.Fatalf("requests not grouped by route: %+v", w.Endpoints)
	}
	data, err := json.Marshal(s)
	if err != nil {
		t.Fatal(err)
	}
	for _, raw := range []string{"devices/123", "devices/456", "test-secret", "/admin/", "/realtime/", "not-a-route"} {
		if strings.Contains(string(data), raw) {
			t.Fatalf("unexpected detail retained in metrics: %s", raw)
		}
	}
}
