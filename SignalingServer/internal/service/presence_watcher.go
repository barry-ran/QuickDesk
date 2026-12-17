package service

import (
	"context"
	"errors"
	"fmt"
	"hash/crc32"
	"log"
	"strings"
	"sync"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
)

// PresenceWatcher publishes device.online.changed transitions. Keyspace
// notifications provide a fast path when Redis enables expired-key events.
// The periodic scan also works without them and retries missed transitions.
type PresenceWatcher struct {
	rdb      *redis.Client
	bus      *EventBus
	presence *PresenceService
	lookup   func(context.Context, string) (*models.Device, error)
	// Keep state changes and event publication ordered for the same device.
	// Bound lock storage independently of the number of devices.
	transitions [64]sync.Mutex
}

func NewPresenceWatcher(
	rdb *redis.Client,
	bus *EventBus,
	presence *PresenceService,
	deviceRepo *repository.DeviceRepository,
) *PresenceWatcher {
	return &PresenceWatcher{rdb: rdb, bus: bus, presence: presence, lookup: deviceRepo.GetByDeviceID}
}

// Start launches two workers. Cancelling ctx stops both.
func (w *PresenceWatcher) Start(ctx context.Context) {
	if w.rdb == nil {
		return
	}
	go w.runForever(ctx)
	go w.runOfflineScanner(ctx)
}

const (
	presenceHbPrefix    = "qd:presence:device:"
	presenceHbSuffix    = ":hb"
	keyspaceExpiryTopic = "__keyevent@0__:expired"
	offlineScanInterval = 5 * time.Second
)

// runForever is the resilient pubsub loop: if the server drops the
// subscription (network blip, Redis restart, CONFIG change) we back off
// briefly and resubscribe. We never give up — the worker is a singleton
// for the process lifetime.
func (w *PresenceWatcher) runForever(ctx context.Context) {
	backoff := time.Second
	const maxBackoff = 30 * time.Second
	for {
		if ctx.Err() != nil {
			return
		}
		if err := w.runOnce(ctx); err != nil {
			log.Printf("[PresenceWatcher] subscription lost: %v (retry in %s)", err, backoff)
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			if backoff < maxBackoff {
				backoff *= 2
				if backoff > maxBackoff {
					backoff = maxBackoff
				}
			}
			continue
		}
		backoff = time.Second
	}
}

func (w *PresenceWatcher) runOnce(ctx context.Context) error {
	sub := w.rdb.Subscribe(ctx, keyspaceExpiryTopic)
	defer sub.Close()
	// Wait for subscription to be accepted.
	if _, err := sub.Receive(ctx); err != nil {
		return err
	}
	ch := sub.Channel()
	log.Printf("[PresenceWatcher] subscribed to %s (expecting notify-keyspace-events=Ex)", keyspaceExpiryTopic)
	for {
		select {
		case <-ctx.Done():
			return nil
		case msg, ok := <-ch:
			if !ok {
				return errors.New("pubsub channel closed")
			}
			w.handleExpiry(ctx, msg.Payload)
		}
	}
}

// handleExpiry extracts device_id from the expired key and publishes
// device.online.changed for the device's current owner. If the device has
// no owner (unbound), nothing to publish to — the wsconn path still
// maintains system-scope state.
func (w *PresenceWatcher) handleExpiry(ctx context.Context, key string) {
	if !strings.HasPrefix(key, presenceHbPrefix) || !strings.HasSuffix(key, presenceHbSuffix) {
		return
	}
	deviceID := key[len(presenceHbPrefix) : len(key)-len(presenceHbSuffix)]
	if deviceID == "" {
		return
	}

	if err := w.Reconcile(ctx, deviceID); err != nil {
		log.Printf("[PresenceWatcher] expiry device=%s: %v", deviceID, err)
	}
}

func (w *PresenceWatcher) runOfflineScanner(ctx context.Context) {
	ticker := time.NewTicker(offlineScanInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := w.scanOffline(ctx); err != nil {
				log.Printf("[PresenceWatcher] offline scan: %v", err)
			}
		}
	}
}

// Redis expiry notifications are optional and not durable. Check only
// remembered devices, in batches, without a SQL query for healthy hosts.
func (w *PresenceWatcher) scanOffline(ctx context.Context) error {
	var cursor uint64
	for {
		ids, next, err := w.rdb.SScan(ctx, presenceKnownOnlineSet, cursor, "", presenceBatchSize).Result()
		if err != nil {
			return err
		}
		states, err := w.presence.ReadStates(ctx, ids)
		if err != nil {
			return err
		}
		for id, state := range states {
			if !state.Online {
				if err := w.Reconcile(ctx, id); err != nil {
					return fmt.Errorf("device=%s: %w", id, err)
				}
			}
		}
		if next == 0 {
			return nil
		}
		cursor = next
	}
}

func (w *PresenceWatcher) deviceLock(id string) *sync.Mutex {
	return &w.transitions[crc32.ChecksumIEEE([]byte(id))%uint32(len(w.transitions))]
}

// SyncSocket samples the actual topology inside the per-device lock. A
// delayed close must not delete a newer lease, or a late ping recreate one.
func (w *PresenceWatcher) SyncSocket(ctx context.Context, id string, connected func() bool) error {
	lock := w.deviceLock(id)
	lock.Lock()
	defer lock.Unlock()
	if connected() {
		return w.presence.MarkWSConnected(ctx, id)
	}
	return w.presence.MarkWSDisconnected(ctx, id)
}

// Reconcile is shared by heartbeat, WS connect/disconnect, expiry and scan.
// Leave the previous state intact on a failed lookup. The next heartbeat
// retries an online transition; the scanner retries a missed offline one.
func (w *PresenceWatcher) Reconcile(ctx context.Context, id string) error {
	lock := w.deviceLock(id)
	lock.Lock()
	defer lock.Unlock()
	ctx, cancel := context.WithTimeout(ctx, offlineScanInterval)
	defer cancel()
	state, err := w.presence.ReadState(ctx, id)
	if err != nil {
		return err
	}
	known, err := w.rdb.SIsMember(ctx, presenceKnownOnlineSet, id).Result()
	if err != nil || known == state.Online {
		return err
	}
	device, err := w.lookup(ctx, id)
	if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
		return fmt.Errorf("lookup owner: %w", err)
	}

	// A reconnect may have completed during the SQL lookup. Re-read before
	// claiming the transition, and publish only if this process won it.
	current, err := w.presence.ReadState(ctx, id)
	if err != nil || current.Online != state.Online {
		return err
	}
	var changed int64
	if current.Online && device != nil {
		changed, err = w.rdb.SAdd(ctx, presenceKnownOnlineSet, id).Result()
	} else {
		changed, err = w.rdb.SRem(ctx, presenceKnownOnlineSet, id).Result()
	}
	if err != nil || changed == 0 || device == nil || device.UserID == nil {
		return err
	}
	log.Printf("[presence] device=%s presence={%s}", id, current.String())
	w.bus.Publish(ctx, Event{
		Type:     EventDeviceOnlineChanged,
		UserID:   *device.UserID,
		DeviceID: id,
		Data: map[string]interface{}{
			"device_id": id,
			"online":    current.Online,
			"logged_in": current.Online && device.LoggedIn,
		},
	})
	return nil
}
