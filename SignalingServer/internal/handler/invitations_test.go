package handler

import (
	"context"
	"encoding/json"
	"github.com/gorilla/websocket"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/service"
)

func TestInvitationAPIAndRelay(t *testing.T) {
	redisServer := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: redisServer.Addr()})
	defer rdb.Close()
	tokens := service.NewTokenService(rdb)
	ctx := context.Background()
	auth, err := tokens.IssueSession(ctx, service.ScopeUser, 7, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	other, err := tokens.IssueSession(ctx, service.ScopeUser, 8, service.SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	invites := service.NewInvitationStore(rdb, func(ctx context.Context, id string, fn func(uint) error) error { return fn(7) })
	host := &signalConn{inviteContext: "unique-host-context", deviceID: "d", out: make(chan []byte, 8)}
	h := &RealtimeHandler{invitations: invites, tokens: tokens, signalHosts: map[string]*signalConn{"d": host}}
	presence := service.NewPresenceService(rdb, "test")
	if err := presence.Heartbeat(ctx, "d"); err != nil {
		t.Fatal(err)
	}
	if err := presence.MarkWSConnected(ctx, "d"); err != nil {
		t.Fatal(err)
	}
	verifier := &HostHandler{realtime: h, presence: presence, tokens: tokens, rateLimit: service.NewRateLimitService(rdb)}
	router := gin.New()
	me := router.Group("/v1/me", middleware.NewUserAuth(tokens).Required())
	me.POST("/devices/:device_id/invitations", h.CreateInvitation)
	me.GET("/devices/:device_id/invitations", h.ListInvitations)
	me.DELETE("/devices/:device_id/invitations/:invitation_id", h.RevokeInvitation)
	router.POST("/v1/devices/:device_id/access-code:verify", verifier.VerifyAccessCode)
	request := func(method, path, token, body string, status int) string {
		t.Helper()
		w := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		req.Header.Set("Content-Type", "application/json")
		router.ServeHTTP(w, req)
		if w.Code != status {
			t.Fatalf("%s %s returned %d, want %d", method, path, w.Code, status)
		}
		return w.Body.String()
	}
	const path = "/v1/me/devices/d/invitations"
	const options = `{"role":"view","expires_in":300,"max_uses":2}`
	request("POST", path, "", options, 401)
	request("POST", path, other.AccessToken, options, 403)
	request("POST", path, auth.AccessToken, `{"role":"root","expires_in":10,"max_uses":40}`, 400)
	var row service.Invitation
	if json.Unmarshal([]byte(request("POST", path, auth.AccessToken, options, 201)), &row) != nil || row.Code == "" {
		t.Fatal("create")
	}
	if strings.Contains(request("GET", path, auth.AccessToken, "", 200), row.Code) {
		t.Fatal("code leaked by list")
	}
	const verifyPath = "/v1/devices/d/access-code:verify"
	verifyRequest := string(mustMarshal(gin.H{"code": row.Code}))
	host.inviteContext = ""
	request("POST", verifyPath, "", verifyRequest, 409)
	host.inviteContext = "unique-host-context"
	var verified verifyCodeResp
	if json.Unmarshal([]byte(request("POST", verifyPath, "", verifyRequest, 200)), &verified) != nil || verified.InviteRole != "view" {
		t.Fatal("verify")
	}
	ticket, err := tokens.ValidateAndExtendSignalToken(ctx, verified.SignalToken)
	if err != nil || ticket.Invitation == nil {
		t.Fatal(err)
	}
	from := &signalConn{role: service.SignalRoleClient, clientID: "qdi_test", deviceID: "d", inviteHost: host, invitation: ticket.Invitation, out: make(chan []byte, 1)}
	const initial = `<iq type="set"><jingle xmlns="urn:xmpp:jingle:1" action="session-initiate" sid="one"/></iq>`
	packet := func(body string) []byte {
		return mustMarshal(gin.H{"payload": body, "client_id": "fake", "qd_invite": gin.H{"role": "control"}})
	}
	for _, msg := range []string{"<iq/>", "<iq>session-initiate</iq>", initial + initial, "unrelated"} {
		h.relayClient(from, host, packet(msg))
	}
	h.relayClient(from, host, []byte(`{"type":"auth_ok","payload":"<iq/>"}`))
	if len(host.out) != 0 {
		t.Fatal("unexpected grant")
	}
	h.relayClient(from, host, packet(initial))
	var got struct {
		ClientID string            `json:"client_id"`
		Grant    map[string]string `json:"qd_invite"`
	}
	if len(host.out) != 1 || json.Unmarshal(<-host.out, &got) != nil || got.ClientID != from.clientID || got.Grant["role"] != "view" ||
		got.Grant["context"] != host.inviteContext || len(got.Grant["verifier"]) != 64 {
		t.Fatal("incorrect grant")
	}
	h.relayClient(from, host, packet(initial))
	if len(host.out) > 0 {
		t.Fatal("replayed session-initiate")
	}
	items, _ := invites.List(ctx, "d", 7)
	if len(items) != 1 || items[0].Remaining != 1 {
		t.Fatal("bad usage count")
	}
	request("DELETE", path+"/"+row.ID, other.AccessToken, "", 403)
	request("DELETE", path+"/"+row.ID, auth.AccessToken, "", 204)
	h.relayClient(from, host, packet(`<iq><jingle action="transport-info" sid="one"/></iq>`))
	if len(host.out) != 1 || strings.Contains(string(<-host.out), "qd_invite") {
		t.Fatal("revocation affected established session")
	}
	from.inviteSID = ""
	h.relayClient(from, host, packet(initial))
	if len(host.out) != 0 || len(from.out) != 1 {
		t.Fatal("revoked ticket accepted")
	}
	from.invitation = nil
	from.clientID = "regular"
	h.relayClient(from, host, packet(initial))
	if len(host.out) != 1 || strings.Contains(string(<-host.out), "qd_invite") {
		t.Fatal("spoofed grant")
	}
}

func TestInvitationSocketIdentityAndSingleUse(t *testing.T) {
	db := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: db.Addr()})
	defer rdb.Close()
	tokens := service.NewTokenService(rdb)
	ctx := context.Background()
	presence := service.NewPresenceService(rdb, "loopback")
	if err := presence.Heartbeat(ctx, "d"); err != nil {
		t.Fatal(err)
	}
	if err := presence.MarkWSConnected(ctx, "d"); err != nil {
		t.Fatal(err)
	}
	host := &signalConn{inviteContext: "server-only-context", deviceID: "d", out: make(chan []byte, 8)}
	h := &RealtimeHandler{tokens: tokens, rdb: rdb, presence: presence, metrics: service.NewMetricsService(),
		signalHosts: map[string]*signalConn{"d": host}, signalClient: map[string]map[string]*signalConn{}}
	router := gin.New()
	router.GET("/signal", h.HandleSignal)
	server := httptest.NewServer(router)
	defer server.Close()
	issue := func(invite bool) string {
		p := service.SignalTokenPayload{Role: service.SignalRoleClient, DeviceID: "d"}
		if invite {
			p.Invitation = &service.InvitationGrant{ID: "id", Owner: 7, Role: "view", Verifier: "redacted"}
		}
		token, _, err := tokens.IssueSignalToken(ctx, p)
		if err != nil {
			t.Fatal(err)
		}
		return token
	}
	check := func(id, token string, ok bool) {
		t.Helper()
		conn, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http")+"/signal", nil)
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		conn.SetReadDeadline(time.Now().Add(3 * time.Second))
		if err = conn.WriteJSON(authFrame{Type: "auth", SignalToken: token, Role: "client", ClientID: id, DeviceID: "d", InviteSupport: true}); err != nil {
			t.Fatal(err)
		}
		var reply map[string]any
		if err = conn.ReadJSON(&reply); err != nil {
			t.Fatal(err)
		}
		if (reply["type"] == "auth_ok") != ok || reply["invite_context"] != nil || reply["qd_invite"] != nil {
			t.Fatalf("unexpected auth status for %q", id)
		}
	}
	check("qdi_x", issue(false), false)
	check("qdl_client_abc", issue(false), false)
	check("normal", issue(true), false)
	check("qdi_bad!", issue(true), false)
	token := issue(true)
	check("qdi_abc123", token, true)
	check("qdi_other", token, false)
	check("qdi_abc123", issue(true), false)
	check("legacy", issue(false), true)
}
