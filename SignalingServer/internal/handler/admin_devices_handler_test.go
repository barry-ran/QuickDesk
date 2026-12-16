package handler

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

func TestAdminDevicesPresenceSortBeforePaging(t *testing.T) {
	// Real Redis protocol and handler, in-memory ordered SQL projection.
	// PostgreSQL sort expressions are covered separately by the repository.
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	presence := service.NewPresenceService(client, "admin-test")
	ctx := context.Background()
	var keys []repository.AdminDeviceKey
	online := map[uint]bool{7: true, 5: true, 2: true}
	for i := 8; i >= 1; i-- {
		id := fmt.Sprintf("%09d", i)
		keys = append(keys, repository.AdminDeviceKey{ID: uint(i), DeviceID: id})
		if online[uint(i)] || i == 8 {
			if err := presence.Heartbeat(ctx, id); err != nil {
				t.Fatal(err)
			}
		}
		if online[uint(i)] || i == 6 {
			if err := presence.MarkWSConnected(ctx, id); err != nil {
				t.Fatal(err)
			}
		}
	}
	db, err := gorm.Open(postgres.New(postgres.Config{}), &gorm.Config{
		DisableAutomaticPing: true, Logger: logger.Discard,
	})
	if err != nil {
		t.Fatal(err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sqlDB.Close() })
	var interrupt bool
	err = db.Callback().Query().Replace("gorm:query", func(tx *gorm.DB) {
		switch rows := tx.Statement.Dest.(type) {
		case *[]repository.AdminDeviceKey:
			if _, exists := tx.Statement.Clauses["LIMIT"]; exists {
				t.Fatal("candidates must not be paged before presence sorting")
			}
			*rows = keys
		case *[]models.Device:
			if interrupt {
				server.FastForward(2 * time.Minute)
			}
			// Simulate an unordered IN result. Never return a real credential.
			for _, key := range keys {
				*rows = append(*rows, models.Device{ID: key.ID, DeviceID: key.DeviceID,
					LoggedIn: true, AccessCode: "redact-this"})
			}
		default:
			t.Fatalf("unexpected SQL destination %T", rows)
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	svc := service.NewDeviceService(repository.NewDeviceRepository(db), nil)
	h := NewAdminDevicesHandler(svc, presence, nil, nil, db)
	router := gin.New()
	router.GET("/v1/admin/devices", h.List)
	type result struct {
		Items []struct {
			ID         uint   `json:"id"`
			Online     bool   `json:"online"`
			LoggedIn   bool   `json:"logged_in"`
			Code       string `json:"access_code"`
			Configured bool   `json:"access_code_set"`
		} `json:"items"`
		Cursor string `json:"next_cursor"`
		Total  int    `json:"total"`
	}
	get := func(query string, status int) result {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(http.MethodGet, "/v1/admin/devices?"+query, nil))
		if w.Code != status {
			t.Fatalf("status %d, want %d", w.Code, status)
		}
		var data result
		if status == http.StatusOK {
			if err := json.Unmarshal(w.Body.Bytes(), &data); err != nil {
				t.Fatal(err)
			}
		}
		return data
	}
	for _, tc := range []struct {
		query string
		want  []uint
	}{
		{"sort=online&order=desc", []uint{7, 5, 2, 8, 6, 4, 3, 1}},
		{"sort=online&order=asc", []uint{8, 6, 4, 3, 1, 7, 5, 2}},
		{"sort=online&order=asc&online=true", []uint{7, 5, 2}},
		{"sort=created_at&order=desc&online=false", []uint{8, 6, 4, 3, 1}},
	} {
		cursor := ""
		var got []uint
		for {
			page := get(tc.query+"&limit=2&cursor="+cursor, http.StatusOK)
			if page.Total != len(tc.want) || len(page.Items) > 2 {
				t.Fatalf("unexpected page size=%d total=%d", len(page.Items), page.Total)
			}
			for _, item := range page.Items {
				if item.Online != online[item.ID] || item.LoggedIn != item.Online || item.Code != "" || !item.Configured {
					t.Fatalf("wrong derived state or credential disclosure for id=%d", item.ID)
				}
				got = append(got, item.ID)
			}
			if page.Cursor == "" {
				break
			}
			if len(got) >= page.Total || len(page.Items) == 0 || page.Cursor == cursor {
				t.Fatal("cursor stalled or emitted beyond final page")
			}
			cursor = page.Cursor
		}
		if !slices.Equal(got, tc.want) {
			t.Fatalf("%s: got %v, want %v", tc.query, got, tc.want)
		}
	}
	get("online=unrecognized", http.StatusBadRequest)
	get("group_id=0", http.StatusBadRequest)
	get("group_id=not-a-number", http.StatusBadRequest)
	interrupt = true
	page := get("sort=online&limit=1", http.StatusOK)
	if len(page.Items) != 1 || page.Items[0].ID != 7 || !page.Items[0].Online {
		t.Fatal("status was re-read between selection and response")
	}
	const badKey = "qd:presence:device:000000007:ws_instances"
	server.Del(badKey)
	if err := server.Set(badKey, "wrong type"); err != nil {
		t.Fatal(err)
	}
	get("sort=online", http.StatusServiceUnavailable)
}

func TestAdminDeviceBatchRejectsAmbiguousRequestsBeforeMutation(t *testing.T) {
	if !validAdminDeviceIDs([]string{"000000001", "123456789"}) {
		t.Fatal("valid public IDs rejected")
	}
	for _, input := range []string{
		`{"op":"delete","ids":[]}`,
		`{"op":"delete","ids":["123456789","123456789"]}`,
		`{"op":"delete","ids":["123456789","bad"]}`,
		`{"op":"assign_group","ids":["123456789"]}`,
		`{"op":"remove_group","ids":["123456789"]}`,
		`{"op":"unexpected","ids":["123456789"]}`,
	} {
		w := httptest.NewRecorder()
		c, _ := gin.CreateTestContext(w)
		c.Request = httptest.NewRequest(http.MethodPost, "/v1/admin/devices:batch", strings.NewReader(input))
		new(AdminDevicesHandler).Batch(c, nil)
		if w.Code != http.StatusBadRequest {
			t.Fatalf("%s: got HTTP %d", input, w.Code)
		}
	}
}
