package service

import (
	"context"
	"errors"
	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
	"quickdesk/signaling/internal/models"
	"strings"
	"testing"
	"time"
)

func accessFixture(t *testing.T) (*DeviceAccess, *models.Device, *miniredis.Miniredis) {
	db := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: db.Addr()})
	t.Cleanup(func() { rdb.Close() })
	d := &models.Device{ID: 56, DeviceID: "123456789", AccessCode: "old"}
	a := &DeviceAccess{rdb: rdb, load: func(_ context.Context, id string) (*models.Device, error) {
		if id != d.DeviceID {
			return nil, ErrAccessDenied
		}
		snapshot := *d
		return &snapshot, nil
	}, edit: func(_ context.Context, id string, fn func(*models.Device) error) error { return fn(d) }}
	return a, d, db
}
func TestAccessPasswordIndependentAndOneShot(t *testing.T) {
	a, d, db := accessFixture(t)
	ctx := context.Background()
	weak, strong := "simple", "example-test-123"
	if _, err := a.Update(ctx, d.DeviceID, AccessUpdate{Password: &weak}); !errors.Is(err, ErrWeakPassword) {
		t.Fatal(err)
	}
	settings, err := a.Update(ctx, d.DeviceID, AccessUpdate{Password: &strong})
	if err != nil || !settings.PasswordSet || !settings.CodeEnabled || d.AccessCode != "old" || d.SecurityHash == strong {
		t.Fatal("independence", err)
	}
	if _, err := a.Password(ctx, d.DeviceID, "incorrect999"); !errors.Is(err, ErrAccessDenied) {
		t.Fatal(err)
	}
	verified, err := a.Password(ctx, d.DeviceID, strong)
	if err != nil {
		t.Fatal(err)
	}
	tokens := NewTokenService(a.rdb)
	ticket, err := a.Issue(ctx, tokens, verified, "host", "view", AccessProof{Method: "password"})
	if err != nil || len(ticket.SessionCode) != 31 || strings.Contains(db.Dump(), ticket.SessionCode) {
		t.Fatal("ticket", err)
	}
	payload, err := tokens.ValidateAndExtendSignalToken(ctx, ticket.SignalToken)
	if err != nil || payload.Invitation.Role != "view" || a.Check(ctx, d.DeviceID, "host", payload.Invitation) != nil {
		t.Fatal("grant", err)
	}
	if _, err := tokens.ValidateAndExtendSignalToken(ctx, ticket.SignalToken); err == nil {
		t.Fatal("ticket replay")
	}
	if a.Check(ctx, d.DeviceID, "other", payload.Invitation) == nil {
		t.Fatal("stale host")
	}
	empty := ""
	if _, err := a.Update(ctx, d.DeviceID, AccessUpdate{Password: &empty}); err != nil {
		t.Fatal(err)
	}
	if a.Check(ctx, d.DeviceID, "host", payload.Invitation) == nil {
		t.Fatal("disabled password")
	}
	payload.Invitation.Access.Deadline = time.Now().Add(-time.Minute).Unix()
	if a.Check(ctx, d.DeviceID, "host", payload.Invitation) == nil {
		t.Fatal("expired")
	}
}
