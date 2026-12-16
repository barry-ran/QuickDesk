package handler

import (
	"context"
	"encoding/json"
	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"net/http/httptest"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"
	"strings"
	"testing"
)

// Only the durable device row, device middleware and host socket are local
// fixtures. User sessions, HTTP handlers, Redis and Jingle grants are real.
func TestAccessRoutesBindEveryGrantToPolicy(t *testing.T) {
	db := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: db.Addr()})
	defer rdb.Close()
	owner := uint(7)
	device := models.Device{DeviceID: "D", ID: 1, UserID: &owner, LoggedIn: true, AccessCode: "old"}
	access := service.NewAccessStore(rdb, func(context.Context, string) (*models.Device, error) { copy := device; return &copy, nil },
		func(_ context.Context, _ string, apply func(*models.Device) error) error { return apply(&device) })
	ctx := context.Background()
	tokens := service.NewTokenService(rdb)
	user, err := tokens.IssueSession(ctx, service.ScopeUser, owner, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	presence := service.NewPresenceService(rdb, "fixture")
	if err := presence.Heartbeat(ctx, "D"); err != nil {
		t.Fatal(err)
	}
	if err := presence.MarkWSConnected(ctx, "D"); err != nil {
		t.Fatal(err)
	}
	host := &signalConn{deviceID: "D", inviteContext: "current-host", out: make(chan []byte, 8)}
	realtime := &RealtimeHandler{access: access, presence: presence, tokens: tokens, signalHosts: map[string]*signalConn{"D": host}}
	verifier := &HostHandler{tokens: tokens, rateLimit: service.NewRateLimitService(rdb), realtime: realtime}
	router := gin.New()
	api := router.Group("/devices/:device_id/access")
	api.GET("/capabilities", realtime.AccessCapabilities)
	api.POST("/connect", verifier.AccessConnect)
	api.POST("/requests", verifier.RequestAccess)
	api.POST("/requests/:request_id/poll", realtime.PollAccess(false))
	deviceAuth := func(c *gin.Context) { c.Set("auth.device_id", "D") }
	api.PUT("/settings", deviceAuth, realtime.AccessSettings)
	api.POST("/requests/:request_id/decision", deviceAuth, realtime.DecideAccess)
	router.POST("/me/devices/:device_id/access/connect", middleware.NewUserAuth(tokens).Required(), realtime.AccountConnect)
	call := func(method, path, raw string, status int) map[string]any {
		t.Helper()
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, strings.NewReader(raw))
		req.Header.Set("Authorization", "Bearer "+user.AccessToken)
		req.Header.Set("Content-Type", "application/json")
		router.ServeHTTP(w, req)
		if w.Code != status {
			t.Fatalf("%s %s status %d want %d", method, path, w.Code, status)
		}
		var data map[string]any
		if status != 204 {
			if err := json.Unmarshal(w.Body.Bytes(), &data); err != nil {
				t.Fatal(err)
			}
		}
		return data
	}
	const local = "/devices/D/access"
	const asUser = "/me/devices/D/access/connect"
	compat := func(expected bool) {
		t.Helper()
		got := call("GET", local+"/capabilities", "", 200)
		if got["legacy_account"] != expected || got["host_supported"] != true {
			t.Fatalf("legacy account should be %v, got %+v", expected, got)
		}
	}
	// The previous release supported invitations but not account proof.
	compat(true)
	host.accessV2 = true
	compat(false)
	host.accessV2 = false
	device.LoggedIn = false
	compat(false)
	device.LoggedIn = true
	device.AccessEpoch = "legacy-relogin"
	compat(true)
	device.AccessCodeDisabled = true
	compat(false)
	device.AccessCodeDisabled = false
	device.UserID = nil
	compat(false)
	device.UserID = &owner
	call("POST", asUser, `{"role":"view"}`, 403)
	call("PUT", local+"/settings", `{"account_id":7}`, 200)
	compat(false)
	call("PUT", local+"/settings", `{"account_id":0}`, 200)
	compat(false)
	call("POST", asUser, `{"role":"view"}`, 403)
	host.accessV2 = true
	call("PUT", local+"/settings", `{"account_id":7,"password":"example-test-123","allow_requests":true}`, 200)
	const password = `{"method":"password","password":"example-test-123","role":"control"}`
	accepted := call("POST", local+"/connect", password, 200)
	deliver := func(result map[string]any, allowed bool) {
		t.Helper()
		token, _ := result["signal_token"].(string)
		payload, err := tokens.ValidateAndExtendSignalToken(ctx, token)
		if err != nil || payload.Invitation == nil || result["session_code"] == nil {
			t.Fatal("missing grant")
		}
		client := &signalConn{deviceID: "D", clientID: "qdi_test", invitation: payload.Invitation, inviteHost: host, out: make(chan []byte, 1)}
		realtime.relayClient(client, host, mustMarshal(gin.H{"payload": `<iq><jingle action="session-initiate" sid="one"/></iq>`}))
		if (len(host.out) > 0) != allowed {
			t.Fatal("policy not enforced")
		}
		if allowed {
			<-host.out
		}
	}
	deliver(accepted, true)
	byPassword := call("POST", local+"/connect", password, 200)
	byAccount := call("POST", asUser, `{"role":"view"}`, 200)
	req := call("POST", local+"/requests", `{"name":"local test","trust_days":0,"role":"file"}`, 201)
	path := local + "/requests/" + req["id"].(string)
	call("POST", path+"/decision", `{"allow":true}`, 204)
	manual := call("POST", path+"/poll", string(mustMarshal(gin.H{"poll_token": req["poll_token"]})), 200)
	call("PUT", local+"/settings", `{"access_code_enabled":false}`, 200)
	for _, item := range []map[string]any{byPassword, byAccount, manual} {
		deliver(item, false)
	}
	if item := (&DeviceHandler{}).toDeviceItem(&device, "", true, true); item.AccessCode != "" {
		t.Fatal("V2 code leaked")
	}
	if device.AccessCode != "old" {
		t.Fatal("ordinary code changed")
	}
}
