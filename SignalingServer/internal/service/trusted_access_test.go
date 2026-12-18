package service

import (
	"context"
	"errors"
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

func TestManualTrustReplacementBoundaries(t *testing.T) {
	for _, mode := range []string{
		"replace", "legacy", "invalid", "wrong-scope", "expired", "rotated", "revoked", "superseded",
		"once", "denied", "cancelled", "unclaimed", "host-changed",
	} {
		t.Run(mode, func(t *testing.T) {
			a, d, db := accessFixture(t)
			d.AllowRequests = true
			ctx := context.Background()
			tokens := NewTokenService(a.rdb)
			const host = "host"
			request := func(in ManualRequest) (AccessRequest, string) {
				t.Helper()
				db.FastForward(16 * time.Second)
				row, token, err := a.Request(ctx, d.DeviceID, host, "same-ip", in)
				if err != nil {
					t.Fatal(err)
				}
				return row, token
			}
			approve := func(row AccessRequest, token string, days int) (*TrustCredential, *InvitationGrant) {
				t.Helper()
				if err := a.Decide(ctx, d.DeviceID, host, row.ID, true, days); err != nil {
					t.Fatal(err)
				}
				result, err := a.Poll(ctx, tokens, d.DeviceID, host, row.ID, token, false)
				if err != nil || result.AccessTicket == nil || (result.Trust == nil) != (days == 0) {
					t.Fatal("unexpected approval", err)
				}
				payload, err := tokens.ValidateAndExtendSignalToken(ctx, result.SignalToken)
				if err != nil || payload.Invitation == nil {
					t.Fatal("missing session grant", err)
				}
				return result.Trust, payload.Invitation
			}
			issue := func() *TrustCredential {
				t.Helper()
				row, token := request(ManualRequest{Name: "same-name", Role: "control", TrustDays: 7})
				cred, grant := approve(row, token, 7)
				if err := a.Check(ctx, d.DeviceID, host, grant); err != nil {
					t.Fatal(err)
				}
				return cred
			}

			// The same name, IP and account do not prove a common controller.
			old, other := issue(), issue()
			oldKey := trustKey(d.DeviceID, old.ID)
			in := ManualRequest{Name: "same-name", Role: "file", TrustDays: 7, TrustID: old.ID, TrustSecret: old.Secret}
			switch mode {
			case "legacy":
				in.TrustID, in.TrustSecret = "", ""
			case "invalid":
				in.TrustSecret = other.Secret
			case "wrong-scope":
				db.HSet(oldKey, "scope", "previous-policy")
			}
			row, token := request(in)
			if strings.Contains(db.Dump(), old.Secret) || strings.Contains(db.Dump(), other.Secret) {
				t.Fatal("plaintext proof stored")
			}
			pending, err := a.Poll(ctx, tokens, d.DeviceID, host, row.ID, token, false)
			if err != nil || pending.Status != "pending" || pending.AccessTicket != nil {
				t.Fatal("proof bypassed approval", err)
			}
			if mode == "denied" {
				if err := a.Decide(ctx, d.DeviceID, host, row.ID, false, 0); err != nil {
					t.Fatal(err)
				}
			} else {
				days := 1
				if mode == "once" {
					days = 0
				}
				next, grant := approve(row, token, days)
				if db.HGet(oldKey, "active") != "1" {
					t.Fatal("old trust changed before first Jingle")
				}
				var newerID string
				switch mode {
				case "expired":
					db.SetTTL(oldKey, time.Second)
					db.FastForward(time.Second)
				case "rotated":
					_, old, err = a.Trusted(ctx, d.DeviceID, old.ID, old.Secret, "view")
					if err != nil {
						t.Fatal(err)
					}
				case "revoked":
					if _, err := a.ManageTrusted(ctx, d.DeviceID, 0, old.ID); err != nil {
						t.Fatal(err)
					}
				case "superseded":
					// A later request with the same proof completed first.
					second, nonce := request(in)
					replacement, newer := approve(second, nonce, 7)
					if err := a.Check(ctx, d.DeviceID, host, newer); err != nil {
						t.Fatal(err)
					}
					newerID = replacement.ID
				case "cancelled":
					if _, err := a.Poll(ctx, tokens, d.DeviceID, host, row.ID, token, true); err != nil {
						t.Fatal(err)
					}
				case "unclaimed":
					db.FastForward(time.Minute)
				}
				connection := host
				if mode == "host-changed" {
					connection = "new-host"
				}
				shouldActivate := mode != "cancelled" && mode != "unclaimed" && mode != "host-changed"
				if err := a.Check(ctx, d.DeviceID, connection, grant); (err == nil) != shouldActivate {
					t.Fatal("unexpected Jingle result", err)
				}
				if newerID != "" && db.HGet(trustKey(d.DeviceID, newerID), "active") != "1" {
					t.Fatal("a late claim removed a newer grant")
				}
				if next != nil {
					key := trustKey(d.DeviceID, next.ID)
					if (db.HGet(key, "active") == "1") != shouldActivate {
						t.Fatal("unexpected new trust state")
					}
					if shouldActivate && (next.Role != "file" || db.TTL(key) > 24*time.Hour || db.TTL(key) < 23*time.Hour) {
						t.Fatal("new trust did not use the approved role and duration")
					}
				}
			}
			if !db.Exists(trustKey(d.DeviceID, other.ID)) {
				t.Fatal("another controller lost its trust")
			}
			removed := mode == "replace" || mode == "revoked" || mode == "expired" || mode == "superseded"
			if db.Exists(oldKey) == removed {
				t.Fatal("incorrect previous trust state")
			}
			if mode == "wrong-scope" {
				return
			}
			_, _, err = a.Trusted(ctx, d.DeviceID, old.ID, old.Secret, "control")
			if removed && !errors.Is(err, ErrTrustInvalid) || !removed && err != nil {
				t.Fatal("unexpected previous credential result", err)
			}
		})
	}
}
