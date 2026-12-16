package service

import (
	"context"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestAccessTrustRequiresApprovalRotationAndRevocation(t *testing.T) {
	a, d, db := accessFixture(t)
	d.AllowRequests = true
	ctx := context.Background()
	tokens := NewTokenService(a.rdb)
	for _, mode := range []string{"revoke", "expire", "policy"} {
		db.FastForward(16 * time.Second)
		row, token, err := a.Request(ctx, d.DeviceID, "host", "ip", ManualRequest{Name: "Browser", Role: "view", TrustDays: 7})
		if err != nil {
			t.Fatal(err)
		}
		if a.Decide(ctx, d.DeviceID, "host", row.ID, true, 30) == nil {
			t.Fatal("approval extended")
		}
		if err = a.Decide(ctx, d.DeviceID, "host", row.ID, true, 1); err != nil {
			t.Fatal(err)
		}
		ticket, err := a.Poll(ctx, tokens, d.DeviceID, "host", row.ID, token, false)
		if err != nil || ticket.Trust == nil {
			t.Fatal("poll", err)
		}
		cred := ticket.Trust
		if strings.Contains(db.Dump(), cred.Secret) {
			t.Fatal("cleartext trust")
		}
		use := func(secret, role string) (*TrustCredential, error) {
			_, replacement, err := a.Trusted(ctx, d.DeviceID, cred.ID, secret, role)
			return replacement, err
		}
		if _, err := use(cred.Secret, "view"); err == nil {
			t.Fatal("activated before handshake")
		}
		payload, err := tokens.ValidateAndExtendSignalToken(ctx, ticket.SignalToken)
		if err != nil || a.Check(ctx, d.DeviceID, "host", payload.Invitation) != nil {
			t.Fatal("handshake", err)
		}
		if _, err := use(cred.Secret, "control"); err == nil {
			t.Fatal("role exceeded")
		}
		var winners atomic.Int32
		var wg sync.WaitGroup
		var next *TrustCredential
		for i := 0; i < 8; i++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				if v, err := use(cred.Secret, "view"); err == nil {
					if winners.Add(1) == 1 {
						next = v
					}
				}
			}()
		}
		wg.Wait()
		if winners.Load() != 1 || next.Secret == cred.Secret || !next.ExpiresAt.Equal(cred.ExpiresAt) {
			t.Fatal("replay")
		}
		list, err := a.ManageTrusted(ctx, d.DeviceID, 0, "")
		if err != nil || len(list) != 1 || list[0].LastUsedAt == nil {
			t.Fatal("missing list", err)
		}
		switch mode {
		case "revoke":
			_, err = a.ManageTrusted(ctx, d.DeviceID, 0, cred.ID)
		case "expire":
			db.FastForward(25 * time.Hour)
		case "policy":
			d.AccessEpoch = "changed"
		}
		if err != nil {
			t.Fatal(err)
		}
		if _, err := use(next.Secret, "view"); err == nil {
			t.Fatal(mode)
		}
	}
}
