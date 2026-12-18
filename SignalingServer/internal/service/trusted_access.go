package service

import (
	"context"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"sort"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"
	"quickdesk/signaling/internal/models"
)

var ErrTrustInvalid = errors.New("invalid trust credential")

type TrustCredential struct {
	ID        string    `json:"id"`
	Secret    string    `json:"secret"`
	Role      string    `json:"role"`
	ExpiresAt time.Time `json:"expires_at"`
}
type TrustedDevice struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Role       string     `json:"role"`
	CreatedAt  time.Time  `json:"created_at"`
	ExpiresAt  time.Time  `json:"expires_at"`
	LastUsedAt *time.Time `json:"last_used_at"`
}

func validTrustID(id string) bool {
	if len(id) != 64 {
		return false
	}
	b, err := hex.DecodeString(id)
	return err == nil && len(b) == 32
}
func validTrustProof(id, secret string) bool {
	return validTrustID(id) && len(secret) == 69 && strings.HasPrefix(secret, "QDT1-")
}
func trustIndex(device string) string    { return "qd:access:trusted:" + device }
func trustKey(device, id string) string  { return trustIndex(device) + ":" + id }
func trustScope(d *models.Device) string { return accessScope(d) }
func roleAllowed(ceiling, role string) bool {
	return (role == "view" || role == "file" || role == "control") && (ceiling == role || ceiling == "control")
}

// Only an active grant can be replaced. This proof never authorizes access:
// the host must still approve the new request, including its role and duration.
type previousTrust struct {
	ID        string
	Digest    string
	ExpiresAt time.Time
}

func (a *DeviceAccess) previousTrust(ctx context.Context, d *models.Device, in ManualRequest) (*previousTrust, error) {
	if in.TrustDays == 0 || !validTrustProof(in.TrustID, in.TrustSecret) {
		return nil, nil
	}
	row, err := a.rdb.HGetAll(ctx, trustKey(d.DeviceID, in.TrustID)).Result()
	if err != nil {
		return nil, err
	}
	expires, err := time.Parse(time.RFC3339Nano, row["expires"])
	digest := invitationID(in.TrustSecret)
	if err != nil || !expires.After(time.Now()) || row["active"] != "1" || row["scope"] != trustScope(d) ||
		subtle.ConstantTimeCompare([]byte(row["digest"]), []byte(digest)) != 1 {
		return nil, nil
	}
	return &previousTrust{ID: in.TrustID, Digest: digest, ExpiresAt: expires}, nil
}

func (a *DeviceAccess) prepareTrust(ctx context.Context, d *models.Device, row requestRecord) (*TrustCredential, error) {
	if row.TrustDays == 0 {
		return nil, nil
	}
	secret, err := randToken()
	if err != nil {
		return nil, err
	}
	now := row.ExpiresAt.Add(-time.Minute)
	cred := &TrustCredential{ID: invitationID(row.ID), Role: row.Role, Secret: "QDT1-" + secret, ExpiresAt: now.AddDate(0, 0, row.TrustDays)}
	key := trustKey(d.DeviceID, cred.ID)
	// A cancellation or abandoned approval cannot leave a reusable grant.
	// It becomes active only after the first Jingle claim consumes the approval.
	_, err = a.rdb.TxPipelined(ctx, func(p redis.Pipeliner) error {
		p.HSet(ctx, key, "scope", trustScope(d), "role", row.Role, "name", row.Name, "digest", invitationID(cred.Secret),
			"created", now.Format(time.RFC3339Nano), "expires", cred.ExpiresAt.Format(time.RFC3339Nano), "days", row.TrustDays)
		p.Expire(ctx, key, time.Minute)
		return nil
	})
	return cred, err
}

// Activation and removal must be atomic. Rotation or revocation during
// approval invalidates the old proof without cancelling the new approval.
var activateTrust = redis.NewScript(`
 if redis.call('HGET',KEYS[1],'scope')~=ARGV[1] or
    redis.call('PTTL',KEYS[1])<=0 or tonumber(ARGV[3])<=0 then return 0 end
 local replace=KEYS[3] and KEYS[3]~=KEYS[1] and
    redis.call('PTTL',KEYS[3])>0 and
    redis.call('HGET',KEYS[3],'active')=='1' and
    redis.call('HGET',KEYS[3],'scope')==ARGV[1] and
    redis.call('HGET',KEYS[3],'digest')==ARGV[5]
 redis.call('HSET',KEYS[1],'active','1')
 redis.call('PEXPIRE',KEYS[1],ARGV[3])
 redis.call('SADD',KEYS[2],ARGV[2])
 redis.call('EXPIRE',KEYS[2],2592000)
 if replace then
    redis.call('DEL',KEYS[3])
    redis.call('SREM',KEYS[2],ARGV[4])
 end
 return 1`)

func (a *DeviceAccess) activateTrust(ctx context.Context, d *models.Device, row requestRecord) error {
	if row.TrustDays == 0 {
		return nil
	}
	id := invitationID(row.ID)
	ttl := time.Until(row.ExpiresAt.Add(-time.Minute).AddDate(0, 0, row.TrustDays))
	keys := []string{trustKey(d.DeviceID, id), trustIndex(d.DeviceID)}
	args := []any{trustScope(d), id, ttl.Milliseconds()}
	if old := row.Previous; old != nil && old.ExpiresAt.After(time.Now()) {
		keys = append(keys, trustKey(d.DeviceID, old.ID))
		args = append(args, old.ID, old.Digest)
	}
	n, err := activateTrust.Run(ctx, a.rdb, keys, args...).Int()
	if err != nil {
		return err
	}
	if n != 1 {
		return ErrTrustInvalid
	}
	return nil
}

var rotateTrust = redis.NewScript(`
 if redis.call("HGET",KEYS[1],"active")~="1" or
    redis.call("HGET",KEYS[1],"scope")~=ARGV[1] or
    redis.call("HGET",KEYS[1],"digest")~=ARGV[2] then return 0 end
 redis.call("HSET",KEYS[1],"digest",ARGV[3],"last",ARGV[4])
 return 1`)

func (a *DeviceAccess) Trusted(ctx context.Context, device, id, secret, role string) (*models.Device, *TrustCredential, error) {
	if !validTrustProof(id, secret) {
		return nil, nil, ErrTrustInvalid
	}
	d, err := a.load(ctx, device)
	if err != nil {
		return nil, nil, err
	}
	key := trustKey(device, id)
	row, err := a.rdb.HGetAll(ctx, key).Result()
	if err != nil {
		return nil, nil, err
	}
	expires, err := time.Parse(time.RFC3339Nano, row["expires"])
	if err != nil || !expires.After(time.Now()) || !roleAllowed(row["role"], role) {
		return nil, nil, ErrTrustInvalid
	}
	token, err := randToken()
	if err != nil {
		return nil, nil, err
	}
	next := &TrustCredential{ID: id, Role: row["role"], Secret: "QDT1-" + token, ExpiresAt: expires}
	n, err := rotateTrust.Run(ctx, a.rdb, []string{key}, trustScope(d), invitationID(secret), invitationID(next.Secret), time.Now().UTC().Format(time.RFC3339Nano)).Int()
	if err != nil {
		return nil, nil, err
	}
	if n != 1 {
		return nil, nil, ErrTrustInvalid
	}
	return d, next, nil
}
func (a *DeviceAccess) checkTrusted(ctx context.Context, d *models.Device, id, role string) error {
	row, err := a.rdb.HGetAll(ctx, trustKey(d.DeviceID, id)).Result()
	if err != nil {
		return err
	}
	if row["active"] != "1" || row["scope"] != trustScope(d) || !roleAllowed(row["role"], role) {
		return ErrTrustInvalid
	}
	return nil
}
func (a *DeviceAccess) ManageTrusted(ctx context.Context, device string, uid uint, revoke string) ([]TrustedDevice, error) {
	d, err := a.load(ctx, device)
	if err != nil {
		return nil, err
	}
	if uid != 0 && accountID(d) != uid {
		return nil, ErrDeviceNotOwned
	}
	index := trustIndex(device)
	if revoke != "" {
		if !validTrustID(revoke) {
			return nil, ErrTrustInvalid
		}
		_, err = a.rdb.TxPipelined(ctx, func(p redis.Pipeliner) error {
			p.Del(ctx, trustKey(device, revoke))
			p.SRem(ctx, index, revoke)
			return nil
		})
		return nil, err
	}
	ids, err := a.rdb.SMembers(ctx, index).Result()
	if err != nil {
		return nil, err
	}
	result := []TrustedDevice{}
	pipe := a.rdb.Pipeline()
	commands := make([]*redis.MapStringStringCmd, len(ids))
	for i, id := range ids {
		commands[i] = pipe.HGetAll(ctx, trustKey(device, id))
	}
	if _, err := pipe.Exec(ctx); err != nil {
		return nil, err
	}
	for i, cmd := range commands {
		row := cmd.Val()
		if len(row) == 0 {
			pipe.SRem(ctx, index, ids[i])
			continue
		}
		if row["scope"] != trustScope(d) || row["active"] != "1" {
			continue
		}
		created, _ := time.Parse(time.RFC3339Nano, row["created"])
		expires, _ := time.Parse(time.RFC3339Nano, row["expires"])
		item := TrustedDevice{ID: ids[i], Name: row["name"], Role: row["role"], CreatedAt: created, ExpiresAt: expires}
		if last, err := time.Parse(time.RFC3339Nano, row["last"]); err == nil {
			item.LastUsedAt = &last
		}
		result = append(result, item)
	}
	_, err = pipe.Exec(ctx)
	sort.Slice(result, func(i, j int) bool { return result[i].CreatedAt.After(result[j].CreatedAt) })
	return result, err
}
