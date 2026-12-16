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
		} else {
			server.SAdd(p.wsInstancesKey(id), "stale")
		}
	}
	counter := &presencePipelineCounter{}
	client.AddHook(counter)
	states, err := p.ReadStates(ctx, append(ids, ids[0]))
	if err != nil {
		t.Fatal(err)
	}
	if len(states) != len(ids) || counter.calls.Load() != 0 || counter.batches.Load() != 4 {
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
