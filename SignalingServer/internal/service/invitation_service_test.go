package service

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestInvitationsAtomicAndScoped(t *testing.T) {
	db := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: db.Addr()})
	defer rdb.Close()
	ctx := context.Background()
	owner := uint(17)
	s := NewInvitationStore(rdb, func(_ context.Context, _ string, f func(uint) error) error { return f(owner) })
	opts := InvitationOptions{Role: "view", ExpiresIn: 300, MaxUses: 3}
	if _, err := s.Create(ctx, "A", 18, opts); !errors.Is(err, ErrDeviceNotOwned) {
		t.Fatal("non-owner issued a code")
	}
	row, err := s.Create(ctx, "A", 17, opts)
	if err != nil || !strings.HasPrefix(row.Code, "QDI1-") || len(row.Code) != 31 {
		t.Fatalf("issue: %v", err)
	}
	items, err := s.List(ctx, "A", owner)
	if err != nil || len(items) != 1 || items[0].Code != "" || items[0].Remaining != 3 {
		t.Fatalf("list: %v", err)
	}
	if strings.Contains(db.Dump(), row.Code) {
		t.Fatal("plaintext code persisted")
	}
	if _, err := s.Resolve(ctx, "B", row.Code); err == nil {
		t.Fatal("code crossed a device")
	}
	grant, err := s.Resolve(ctx, "A", row.Code)
	if err != nil {
		t.Fatal(err)
	}
	mac := hmac.New(sha256.New, []byte("A"))
	mac.Write([]byte("A" + row.Code))
	if grant.Verifier != hex.EncodeToString(mac.Sum(nil)) {
		t.Fatal("bad verifier")
	}
	owner = 18
	if err := s.Consume(ctx, "A", *grant); err == nil {
		t.Fatal("grant survived owner change")
	}
	owner = 17
	var successes atomic.Int32
	var group sync.WaitGroup
	for i := 0; i < 24; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			if s.Consume(ctx, "A", *grant) == nil {
				successes.Add(1)
			}
		}()
	}
	group.Wait()
	if successes.Load() != 3 {
		t.Fatalf("accepted %d", successes.Load())
	}
	if _, err := s.Resolve(ctx, "A", row.Code); err == nil {
		t.Fatal("exhausted code accepted")
	}
	for _, mode := range []string{"expire", "revoke", "rebind"} {
		row, err = s.Create(ctx, "A", owner, opts)
		if err != nil {
			t.Fatal(err)
		}
		grant, err = s.Resolve(ctx, "A", row.Code)
		if err != nil {
			t.Fatal(err)
		}
		switch mode {
		case "expire":
			db.FastForward(301 * time.Second)
		case "revoke":
			err = s.Revoke(ctx, "A", owner, row.ID)
		case "rebind":
			err = s.invalidate(ctx, "A")
		}
		if err != nil || s.Consume(ctx, "A", *grant) == nil {
			t.Fatal(mode, err)
		}
	}
}

func TestInvitationSignalTicketOneUse(t *testing.T) {
	db := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: db.Addr()})
	defer rdb.Close()
	s := NewTokenService(rdb)
	ctx := context.Background()
	for _, temp := range []bool{false, true} {
		payload := SignalTokenPayload{DeviceID: "42", Role: SignalRoleClient}
		if temp {
			payload.Invitation = &InvitationGrant{ID: "invite", Role: "file"}
		}
		tok, _, err := s.IssueSignalToken(ctx, payload)
		if err != nil {
			t.Fatal(err)
		}
		for i := 0; i < 2; i++ {
			got, err := s.ValidateAndExtendSignalToken(ctx, tok)
			if temp && i == 1 {
				if !errors.Is(err, ErrTokenNotFound) {
					t.Fatal("one shot ticket reused")
				}
				continue
			}
			a, _ := json.Marshal(got)
			b, _ := json.Marshal(payload)
			if err != nil || string(a) != string(b) {
				t.Fatal("ticket changed", err)
			}
		}
	}
}
