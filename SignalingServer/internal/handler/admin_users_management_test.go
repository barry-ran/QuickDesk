package handler

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"
)

func TestAdminUserCursorKeepsLegacyIDAndRejectsWrongOrder(t *testing.T) {
	p := CursorParams{Sort: "id", Order: "desc"}
	u := models.User{ID: 10, DeviceCount: 0}
	p.Cursor = nextUserCursor(p, u)
	if p.Cursor != EncodeCursor(CursorPayload{OffsetID: 10}) {
		t.Fatal("legacy key changed")
	}
	cur, key, err := userCursor(p)
	if err != nil || cur.OffsetID != 10 || key != nil {
		t.Fatal("ID cursor no longer accepted")
	}
	p.Sort = "device_count"
	p.Cursor = nextUserCursor(p, u)
	_, key, err = userCursor(p)
	if err != nil || key == nil || *key != "0" {
		t.Fatal("zero sort key discarded")
	}
	p.Order = "asc"
	if _, _, err := userCursor(p); err == nil {
		t.Fatal("cursor incorrectly accepted across sorts")
	}
}

func TestManagedCreationCarriesDisabledStatusAndQuota(t *testing.T) {
	var input adminCreateUserReq
	if err := json.Unmarshal([]byte(`{"status":false,"device_count":8}`), &input); err != nil {
		t.Fatal(err)
	}
	if input.Status == nil || *input.Status || input.DeviceCount != 8 {
		t.Fatal("create request dropped fields")
	}
}

func TestDisabledUserSessionsAreTerminated(t *testing.T) {
	cache := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: cache.Addr()})
	defer rdb.Close()
	h := &AdminUsersHandler{tokens: service.NewTokenService(rdb), bus: service.NewEventBus(rdb)}
	ctx := context.Background()
	c, _ := gin.CreateTestContext(httptest.NewRecorder())
	c.Request = httptest.NewRequest("PATCH", "/v1/admin/users/7", nil)
	one, err := h.tokens.IssueSession(ctx, service.ScopeUser, 7, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	other, err := h.tokens.IssueSession(ctx, service.ScopeUser, 8, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	off := false
	patch := adminPatchUserReq{Status: &off}
	reason := patch.revocationReason()
	if reason != "admin_user_disabled" {
		t.Fatal("disable did not request revocation")
	}
	if err := h.revoke(c, 7); err != nil {
		t.Fatal(err)
	}
	h.notifyRevoked(c, 7, reason)
	if _, err := h.tokens.VerifyAccessToken(ctx, service.ScopeUser, one.AccessToken); err == nil {
		t.Fatal("disabled user session remains usable")
	}
	if _, err := h.tokens.VerifyAccessToken(ctx, service.ScopeUser, other.AccessToken); err != nil {
		t.Fatal("other user affected")
	}
}
