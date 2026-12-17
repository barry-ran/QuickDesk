package service

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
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
		detail, err := p.ReadState(ctx, id)
		if err != nil || states[id] != want || detail != want {
			t.Fatalf("device %s: list=%v detail=%v want=%v err=%v", id, states[id], detail, want, err)
		}
	}
	server.FastForward(presenceInstanceTTL + time.Second)
	if state, err := p.ReadState(ctx, "0"); err != nil || state.Online {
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
	if state, err := current.ReadState(ctx, id); err != nil || !state.Online || state.WSCount != 1 {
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
	if got, err := old.ReadState(ctx, id); err != nil || got.WSCount != 2 {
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

func TestPresenceTransitionsRecoverWithoutExpiryEvents(t *testing.T) {
	ctx := context.Background()
	store := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: store.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	p := NewPresenceService(client, "test")
	bus := NewEventBus(client)
	t.Cleanup(func() { close(bus.workQueue) })
	owner := uint(7)
	const id = "123"
	unavailable := errors.New("temporary database outage")
	lookupErr := unavailable
	renewDuringLookup := false
	w := PresenceWatcher{rdb: client, presence: p, bus: bus, lookup: func(ctx context.Context, id string) (*models.Device, error) {
		if lookupErr != nil {
			return nil, lookupErr
		}
		if renewDuringLookup {
			if err := p.Heartbeat(ctx, id); err != nil {
				return nil, err
			}
		}
		return &models.Device{DeviceID: id, UserID: &owner, LoggedIn: true}, nil
	}}
	assertEvents := func(expected ...bool) {
		t.Helper()
		replay, err := bus.EventsSinceRev(ctx, owner, 0)
		if err != nil || len(replay.Events) != len(expected) {
			t.Fatalf("events=%v want=%v err=%v", replay.Events, expected, err)
		}
		for i, online := range expected {
			e := replay.Events[i]
			if e.Type != EventDeviceOnlineChanged || e.DeviceID != id || e.Data["online"] != online || e.Data["logged_in"] != online {
				t.Fatalf("wrong event: %+v", e)
			}
		}
	}
	if err := p.Heartbeat(ctx, id); err != nil {
		t.Fatal(err)
	}
	if err := w.SyncSocket(ctx, id, func() bool { return true }); err != nil {
		t.Fatal(err)
	}
	if err := w.Reconcile(ctx, id); !errors.Is(err, unavailable) {
		t.Fatal("owner lookup failure was ignored")
	}
	assertEvents()
	lookupErr = nil
	if err := w.Reconcile(ctx, id); err != nil {
		t.Fatal(err)
	}
	assertEvents(true)

	// An unavailable presence store must not fabricate an offline event.
	store.Del(p.wsInstancesKey(id))
	store.Set(p.wsInstancesKey(id), "wrong type")
	if err := w.scanOffline(ctx); err == nil {
		t.Fatal("scan ignored redis failure")
	}
	store.Del(p.wsInstancesKey(id))
	store.SAdd(p.wsInstancesKey(id), "test")
	store.Del(p.hbKey(id))
	lookupErr = unavailable
	w.handleExpiry(ctx, p.hbKey(id))
	if err := w.scanOffline(ctx); !errors.Is(err, unavailable) {
		t.Fatal("lost candidate while database was unavailable")
	}
	assertEvents(true)

	lookupErr = nil
	renewDuringLookup = true
	if err := w.scanOffline(ctx); err != nil {
		t.Fatal(err)
	}
	assertEvents(true)
	renewDuringLookup = false
	store.Del(p.hbKey(id))
	var wg sync.WaitGroup
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := w.scanOffline(ctx); err != nil {
				t.Error(err)
			}
		}()
	}
	wg.Wait()
	assertEvents(true, false)
	if err := p.Heartbeat(ctx, id); err != nil {
		t.Fatal(err)
	}
	if err := w.Reconcile(ctx, id); err != nil {
		t.Fatal(err)
	}
	assertEvents(true, false, true)
	lookupErr = gorm.ErrRecordNotFound
	if err := w.SyncSocket(ctx, id, func() bool { return false }); err != nil {
		t.Fatal(err)
	}
	if err := w.scanOffline(ctx); err != nil || client.SCard(ctx, presenceKnownOnlineSet).Val() != 0 {
		t.Fatalf("deleted device retained: %v", err)
	}
	assertEvents(true, false, true)
}
