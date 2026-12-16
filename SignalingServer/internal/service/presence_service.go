package service

import (
	"context"
	"fmt"
	"log"
	"slices"
	"time"

	"github.com/redis/go-redis/v9"
)

// PresenceService manages the two Redis signals that together define
// whether a device is "online":
//
//	qd:presence:device:{id}:hb           TTL 90s, refreshed by heartbeat
//	qd:presence:device:{id}:ws:{inst}    TTL 24h, one per host signaling WS
//	                                      connection; instance UUID prevents
//	                                      the old-process DEL from stomping
//	                                      a new process's key (§2.14)
//	qd:presence:instance:{inst}          TTL 15s, refreshed by each live
//	                                      SignalingServer process. Stale ws
//	                                      keys from crashed/restarted servers
//	                                      are ignored once their instance key
//	                                      expires.
//
// A device is online iff hb exists AND at least one ws:* key exists.
// Either signal alone isn't enough — see §2.4 rationale.
type PresenceService struct {
	rdb        *redis.Client
	instanceID string // unique per running SignalingServer process
}

// PresenceState is the composite returned by IsOnline.
type PresenceState struct {
	Heartbeat bool
	WSCount   int
	Online    bool
}

func (s PresenceState) String() string {
	return fmt.Sprintf("hb=%t ws_count=%d online=%t", s.Heartbeat, s.WSCount, s.Online)
}

// OfflineReason returns the authoritative reason a device is unavailable.
// It is empty while the composite presence state is online.
func (s PresenceState) OfflineReason() string {
	if s.Online {
		return ""
	}
	if !s.Heartbeat && s.WSCount == 0 {
		return "no_heartbeat_and_no_ws"
	}
	if !s.Heartbeat {
		return "heartbeat_missing"
	}
	return "ws_disconnected"
}

const (
	presenceHeartbeatTTL   = 90 * time.Second
	presenceWSTTL          = 24 * time.Hour
	presenceInstanceTTL    = 15 * time.Second
	presenceInstanceTick   = 5 * time.Second
	presenceKnownOnlineSet = "qd:presence:devices:known_online"
)

func NewPresenceService(rdb *redis.Client, instanceID string) *PresenceService {
	return &PresenceService{rdb: rdb, instanceID: instanceID}
}

func (p *PresenceService) hbKey(deviceID string) string {
	return fmt.Sprintf("qd:presence:device:%s:hb", deviceID)
}

func (p *PresenceService) wsKey(deviceID, instance string) string {
	return fmt.Sprintf("qd:presence:device:%s:ws:%s", deviceID, instance)
}

func (p *PresenceService) wsInstancesKey(deviceID string) string {
	return fmt.Sprintf("qd:presence:device:%s:ws_instances", deviceID)
}

func (p *PresenceService) instanceKey(instance string) string {
	return fmt.Sprintf("qd:presence:instance:%s", instance)
}

// Start keeps this server instance marked as live so stale WS presence keys
// from old processes don't keep devices falsely online after a restart.
func (p *PresenceService) Start(ctx context.Context) {
	if p == nil || p.rdb == nil {
		return
	}
	go func() {
		_ = p.markInstanceAlive(ctx)
		ticker := time.NewTicker(presenceInstanceTick)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				_ = p.markInstanceAlive(ctx)
			}
		}
	}()
}

func (p *PresenceService) markInstanceAlive(ctx context.Context) error {
	return p.rdb.Set(ctx, p.instanceKey(p.instanceID), "1", presenceInstanceTTL).Err()
}

// Heartbeat refreshes the heartbeat TTL for deviceID. Called from
// POST /v1/devices/:id/heartbeat.
func (p *PresenceService) Heartbeat(ctx context.Context, deviceID string) error {
	return p.rdb.Set(ctx, p.hbKey(deviceID), "1", presenceHeartbeatTTL).Err()
}

// MarkWSConnected records that this instance holds a signaling WS for
// deviceID. Called when the host signaling WS auth succeeds.
func (p *PresenceService) MarkWSConnected(ctx context.Context, deviceID string) error {
	if err := p.markInstanceAlive(ctx); err != nil {
		return err
	}
	pipe := p.rdb.Pipeline()
	pipe.Set(ctx, p.wsKey(deviceID, p.instanceID), "1", presenceWSTTL)
	pipe.SAdd(ctx, p.wsInstancesKey(deviceID), p.instanceID)
	pipe.Expire(ctx, p.wsInstancesKey(deviceID), presenceWSTTL)
	_, err := pipe.Exec(ctx)
	return err
}

// RefreshWSPresence renews the WS presence lease for an already authenticated
// host signaling connection. A long-lived WebSocket must renew this lease so
// it remains online beyond presenceWSTTL.
func (p *PresenceService) RefreshWSPresence(ctx context.Context, deviceID string) error {
	return p.MarkWSConnected(ctx, deviceID)
}

// MarkWSDisconnected deletes this instance's WS presence key for deviceID.
// It's safe to call even when the key doesn't exist.
func (p *PresenceService) MarkWSDisconnected(ctx context.Context, deviceID string) error {
	pipe := p.rdb.Pipeline()
	pipe.Del(ctx, p.wsKey(deviceID, p.instanceID))
	pipe.SRem(ctx, p.wsInstancesKey(deviceID), p.instanceID)
	_, err := pipe.Exec(ctx)
	return err
}

// RememberOnlineCandidate records that deviceID has been observed online or
// close to online. It returns true only when this process won the transition
// from "not remembered" to "remembered", which callers use to publish a
// single online event instead of spamming on every heartbeat.
func (p *PresenceService) RememberOnlineCandidate(ctx context.Context, deviceID string) bool {
	return p.rdb.SAdd(ctx, presenceKnownOnlineSet, deviceID).Val() > 0
}

// ForgetOnlineCandidate removes deviceID from the remembered-online set. It
// returns true when the device was present, letting offline producers suppress
// duplicate offline events from keyspace notifications, WS close, and the
// fallback scanner.
func (p *PresenceService) ForgetOnlineCandidate(ctx context.Context, deviceID string) bool {
	return p.rdb.SRem(ctx, presenceKnownOnlineSet, deviceID).Val() > 0
}

func (p *PresenceService) KnownOnlineCandidates(ctx context.Context) []string {
	ids, err := p.rdb.SMembers(ctx, presenceKnownOnlineSet).Result()
	if err != nil {
		log.Printf("[Presence] smembers known online failed: %v", err)
		return nil
	}
	return ids
}

// State and list requests must use the same heartbeat and live-instance rule.
func (p *PresenceService) State(ctx context.Context, deviceID string) PresenceState {
	return p.BulkState(ctx, []string{deviceID})[deviceID]
}

// IsOnline is a convenience for State(...).Online.
func (p *PresenceService) IsOnline(ctx context.Context, deviceID string) bool {
	return p.State(ctx, deviceID).Online
}

// BulkState retains the existing fail-closed behavior for callers that do
// not need to distinguish unavailable presence data from offline devices.
func (p *PresenceService) BulkState(ctx context.Context, deviceIDs []string) map[string]PresenceState {
	states, err := p.ReadStates(ctx, deviceIDs)
	if err != nil {
		log.Printf("[Presence] read states failed: %v", err)
		return map[string]PresenceState{}
	}
	return states
}

const presenceBatchSize = 512

// A newer connection may renew the lease after the read pipeline finishes.
// Only prune the index if that lease is still absent at the time of removal.
const pruneExpiredWS = `
if redis.call('EXISTS', KEYS[1]) == 0 then
    return redis.call('SREM', KEYS[2], ARGV[1])
end
return 0
`

// ReadStates batches heartbeat and WS membership reads, then checks each
// indexed socket lease and each distinct signaling instance. Checking the
// instance alone would count stale memberships in a set that another process
// keeps alive every time its own socket is refreshed.
func (p *PresenceService) ReadStates(ctx context.Context, deviceIDs []string) (map[string]PresenceState, error) {
	out := make(map[string]PresenceState, len(deviceIDs))
	type inputs struct {
		hb *redis.IntCmd
		ws *redis.StringSliceCmd
	}
	live := make(map[string]*redis.IntCmd)
	for chunk := range slices.Chunk(deviceIDs, presenceBatchSize) {
		pipe := p.rdb.Pipeline()
		batch := make(map[string]inputs, len(chunk))
		for _, id := range chunk {
			if _, ok := out[id]; ok {
				continue
			}
			if _, ok := batch[id]; !ok {
				batch[id] = inputs{pipe.Exists(ctx, p.hbKey(id)), pipe.SMembers(ctx, p.wsInstancesKey(id))}
			}
		}
		if _, err := pipe.Exec(ctx); err != nil {
			return nil, err
		}
		leases := make(map[string][]*redis.IntCmd)
		for id, in := range batch {
			if len(in.ws.Val()) == 0 {
				continue
			}
			leases[id] = make([]*redis.IntCmd, len(in.ws.Val()))
			for i, instance := range in.ws.Val() {
				if instance == "" {
					continue
				}
				leases[id][i] = pipe.Exists(ctx, p.wsKey(id, instance))
				if live[instance] == nil {
					live[instance] = pipe.Exists(ctx, p.instanceKey(instance))
				}
			}
		}
		if _, err := pipe.Exec(ctx); err != nil {
			return nil, err
		}
		for id, in := range batch {
			state := PresenceState{Heartbeat: in.hb.Val() > 0}
			for i, instance := range in.ws.Val() {
				if instance == "" {
					continue
				}
				if leases[id][i].Val() == 0 {
					pipe.Eval(ctx, pruneExpiredWS, []string{p.wsKey(id, instance), p.wsInstancesKey(id)}, instance)
				} else if live[instance].Val() > 0 {
					state.WSCount++
				}
			}
			state.Online = state.Heartbeat && state.WSCount > 0
			out[id] = state
		}
		if _, err := pipe.Exec(ctx); err != nil {
			// Cleanup is optional. Do not lose a valid presence read when
			// an installation does not grant script execution.
			log.Printf("[Presence] stale WS index cleanup failed: %v", err)
		}
	}
	return out, nil
}

// BulkOnline looks up multiple device IDs at once, returning a map of
// deviceID → online. Used by list endpoints like GET /v1/me/devices so we
// don't do N round-trips.
func (p *PresenceService) BulkOnline(ctx context.Context, deviceIDs []string) map[string]bool {
	out := make(map[string]bool, len(deviceIDs))
	states := p.BulkState(ctx, deviceIDs)
	for id, state := range states {
		out[id] = state.Online
	}
	return out
}
