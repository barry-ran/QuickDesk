package config

import (
	"github.com/gin-gonic/gin"
	"net/http/httptest"
	"testing"
)

func TestProxyBoundary(t *testing.T) {
	r := gin.New()
	if err := r.SetTrustedProxies(splitAndTrim("127.0.0.1, ::1,192.0.2.7/32")); err != nil {
		t.Fatal(err)
	}
	r.GET("/", func(c *gin.Context) { c.String(200, c.ClientIP()) })
	for _, row := range []struct{ peer, expected string }{
		{"127.0.0.1:50000", "198.51.100.8"},
		{"192.0.2.7:8000", "198.51.100.8"},
		{"203.0.113.25:60000", "203.0.113.25"},
	} {
		req := httptest.NewRequest("GET", "/", nil)
		req.RemoteAddr = row.peer
		req.Header.Set("X-Forwarded-For", "198.51.100.8")
		w := httptest.NewRecorder()
		r.ServeHTTP(w, req)
		if got := w.Body.String(); got != row.expected {
			t.Errorf("peer %s got %q, want %q", row.peer, got, row.expected)
		}
	}
}
