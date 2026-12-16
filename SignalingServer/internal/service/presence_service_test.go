package service

import (
	"context"
	"fmt"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

type presencePipelineCounter struct {
	batches atomic.Int32
	calls   atomic.Int32
}

func (c *presencePipelineCounter) DialHook(next redis.DialHook) redis.DialHook {
	return next
}

func (c *presencePipelineCounter) ProcessHook(next redis.ProcessHook) redis.ProcessHook {
	return func(ctx context.Context, cmd redis.Cmder) error {
		c.calls.Add(1)
		return next(ctx, cmd)
	}
}

func (c *presencePipelineCounter) ProcessPipelineHook(next redis.ProcessPipelineHook) redis.ProcessPipelineHook {
	return func(ctx context.Context, cmds []redis.Cmder) error {
		c.batches.Add(1)
		return next(ctx, cmds)
	}
}

func TestPresenceReadsAreBatchedAndUseTheSameSignalsAsDetail(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	p := NewPresenceService(client, "live")
	ctx := context.Background()
	if err := p.markInstanceAlive(ctx); err != nil {
		t.Fatal(err)
	}
	ids := make([]string, presenceBatchSize*2+1)
	for i := range ids {
		id := fmt.Sprint(i)
		ids[i] = id
		if i%4 != 1 {
			server.Set(p.hbKey(id), "1")
		}
		if i%4 != 2 {
			server.SAdd(p.wsInstancesKey(id), "live", "stale")
			server.Set(p.wsKey(id, "live"), "1")
		} else {
			server.SAdd(p.wsInstancesKey(id), "stale")
		}
		server.Set(p.wsKey(id, "stale"), "1")
	}
	counter := &presencePipelineCounter{}
	client.AddHook(counter)
	states, err := p.ReadStates(ctx, append(ids, ids[0]))
	if err != nil {
		t.Fatal(err)
	}
	if len(states) != len(ids) || counter.calls.Load() != 0 || counter.batches.Load() != 6 {
		t.Fatalf("got %d states in %d pipelines and %d single commands", len(states), counter.batches.Load(), counter.calls.Load())
	}
	for id, want := range map[string]PresenceState{
		"0": {Heartbeat: true, WSCount: 1, Online: true},
		"1": {WSCount: 1},
		"2": {Heartbeat: true},
	} {
		if states[id] != want || p.State(ctx, id) != want {
			t.Fatalf("device %s: list=%v detail=%v want=%v", id, states[id], p.State(ctx, id), want)
		}
	}
	server.FastForward(presenceInstanceTTL + time.Second)
	if p.IsOnline(ctx, "0") {
		t.Fatal("expired instance counted as live")
	}
	server.Set(p.wsInstancesKey("bad"), "wrong type")
	if _, err := p.ReadStates(ctx, []string{"bad"}); err == nil {
		t.Fatal("presence read failure was mistaken for an offline row")
	}
}

func TestPresenceReadsIgnoreExpiredSocketEvenWhenInstanceIsLive(t *testing.T) {
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	ctx := context.Background()
	old := NewPresenceService(client, "old")
	current := NewPresenceService(client, "current")
	const id = "123456789"
	if err := old.MarkWSConnected(ctx, id); err != nil {
		t.Fatal(err)
	}
	server.FastForward(23 * time.Hour)
	if err := current.MarkWSConnected(ctx, id); err != nil {
		t.Fatal(err)
	}
	server.FastForward(2 * time.Hour)
	for _, instance := range []*PresenceService{old, current} {
		if err := instance.markInstanceAlive(ctx); err != nil {
			t.Fatal(err)
		}
	}
	if err := current.Heartbeat(ctx, id); err != nil {
		t.Fatal(err)
	}
	if state := current.State(ctx, id); !state.Online || state.WSCount != 1 {
		t.Fatalf("expired socket counted: %v", state)
	}
	if members := client.SMembers(ctx, current.wsInstancesKey(id)).Val(); len(members) != 1 || members[0] != "current" {
		t.Fatalf("stale membership was not pruned: %v", members)
	}
	if err := old.RefreshWSPresence(ctx, id); err != nil {
		t.Fatal(err)
	}
	// A late cleanup command issued before the renewal must now be a no-op.
	keys := []string{old.wsKey(id, old.instanceID), old.wsInstancesKey(id)}
	if removed, err := client.Eval(ctx, pruneExpiredWS, keys, old.instanceID).Int(); err != nil || removed != 0 {
		t.Fatalf("renewed lease removed: %d %v", removed, err)
	}
	if got := old.State(ctx, id); got.WSCount != 2 {
		t.Fatalf("lost a live socket: %v", got)
	}
}

func TestRefreshWSPresenceRenewsDeviceLease(t *testing.T) {
	redisServer := miniredis.RunT(t)
	redisClient := redis.NewClient(&redis.Options{Addr: redisServer.Addr()})
	t.Cleanup(func() { _ = redisClient.Close() })

	presence := NewPresenceService(redisClient, "instance-a")
	deviceID := "device-a"
	ctx := context.Background()

	if err := presence.MarkWSConnected(ctx, deviceID); err != nil {
		t.Fatalf("MarkWSConnected() error = %v", err)
	}

	redisServer.FastForward(time.Hour)

	if err := presence.RefreshWSPresence(ctx, deviceID); err != nil {
		t.Fatalf("RefreshWSPresence() error = %v", err)
	}

	if ttl := redisServer.TTL(presence.wsKey(deviceID, presence.instanceID)); ttl <= 23*time.Hour {
		t.Fatalf("WS presence TTL = %v, want renewed near %v", ttl, presenceWSTTL)
	}
	if ttl := redisServer.TTL(presence.wsInstancesKey(deviceID)); ttl <= 23*time.Hour {
		t.Fatalf("WS instance-set TTL = %v, want renewed near %v", ttl, presenceWSTTL)
	}
}

func TestPresenceStateOfflineReason(t *testing.T) {
	tests := []struct {
		name  string
		state PresenceState
		want  string
	}{
		{"online", PresenceState{Heartbeat: true, WSCount: 1, Online: true}, ""},
		{"heartbeat missing", PresenceState{Heartbeat: false, WSCount: 1}, "heartbeat_missing"},
		{"ws disconnected", PresenceState{Heartbeat: true, WSCount: 0}, "ws_disconnected"},
		{"both missing", PresenceState{}, "no_heartbeat_and_no_ws"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := tt.state.OfflineReason(); got != tt.want {
				t.Fatalf("OfflineReason() = %q, want %q", got, tt.want)
			}
		})
	}
}
