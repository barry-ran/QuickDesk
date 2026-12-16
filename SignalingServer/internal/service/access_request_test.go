package service

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestAccessManualLifecycle(t *testing.T) {
	a, d, db := accessFixture(t)
	ctx := context.Background()
	tokens := NewTokenService(a.rdb)
	test := ManualRequest{Name: "Viewer", Role: "view"}
	id := d.DeviceID
	issue := func() (AccessRequest, string, error) { return a.Request(ctx, id, "session", "localhost", test) }
	if _, _, err := issue(); !errors.Is(err, ErrRequestsDisabled) {
		t.Fatal(err)
	}
	d.AllowRequests = true
	for _, action := range []string{"expire", "deny", "cancel", "connect", "hostChange"} {
		db.FastForward(16 * time.Second)
		r, token, err := issue()
		if err != nil {
			t.Fatal(action, err)
		}
		if _, _, err := issue(); !errors.Is(err, ErrRequestBusy) {
			t.Fatal(err)
		}
		if _, err := a.Poll(ctx, tokens, id, "session", r.ID, "wrong", false); err == nil {
			t.Fatal("poll token bypass")
		}
		if _, err := a.Poll(ctx, tokens, id, "session", r.ID, token, false); err != nil {
			t.Fatal(err)
		}
		if action == "expire" {
			db.FastForward(time.Minute)
			if a.Decide(ctx, id, "session", r.ID, true, 0) == nil {
				t.Fatal("expired")
			}
			continue
		}
		if err := a.Decide(ctx, id, "session", r.ID, action != "deny", 0); err != nil {
			t.Fatal(err)
		}
		if a.Decide(ctx, id, "session", r.ID, true, 0) == nil {
			t.Fatal("double decision")
		}
		result, err := a.Poll(ctx, tokens, id, "session", r.ID, token, false)
		if err != nil {
			t.Fatal(err)
		}
		if action == "deny" {
			if result.Status != "denied" || result.AccessTicket != nil {
				t.Fatal("denial")
			}
			continue
		}
		payload, err := tokens.ValidateAndExtendSignalToken(ctx, result.SignalToken)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := a.Poll(ctx, tokens, id, "session", r.ID, token, false); err == nil {
			t.Fatal("double claim")
		}
		if action == "cancel" {
			if _, err := a.Poll(ctx, tokens, id, "session", r.ID, token, true); err != nil {
				t.Fatal(err)
			}
		}
		host := "session"
		if action == "hostChange" {
			host = "new"
		}
		if (a.Check(ctx, id, host, payload.Invitation) == nil) != (action == "connect") {
			t.Fatal(action)
		}
		if action == "connect" && a.Check(ctx, id, host, payload.Invitation) == nil {
			t.Fatal("grant replay")
		}
	}
}
