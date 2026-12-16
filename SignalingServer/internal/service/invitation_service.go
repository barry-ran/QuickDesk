package service

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"time"

	"quickdesk/signaling/internal/models"

	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
)

const InvitationPrefix = "QDI1-"

var ErrInvalidInvitation = errors.New("invalid or expired invitation")

type InvitationOptions struct {
	Role      string `json:"role" binding:"required,oneof=view file control"`
	ExpiresIn int    `json:"expires_in" binding:"required,oneof=300 1800 3600 86400"`
	MaxUses   int    `json:"max_uses" binding:"min=1,max=20"`
}
type Invitation struct {
	ID        string    `json:"id"`
	Code      string    `json:"code,omitempty"`
	Role      string    `json:"role"`
	ExpiresAt time.Time `json:"expires_at"`
	MaxUses   int       `json:"max_uses"`
	Remaining int       `json:"remaining"`
}

// InvitationGrant is carried only by the one-shot Redis signal ticket.
// Neither this value nor the HMAC may be included in a public API response.
type InvitationGrant struct {
	Access   *AccessProof `json:"access,omitempty"`
	ID       string       `json:"id"`
	Owner    uint         `json:"owner"`
	Role     string       `json:"role"`
	Verifier string       `json:"verifier"`
}

type InvitationService struct {
	rdb   *redis.Client
	guard func(context.Context, string, func(uint) error) error
}

// NewInvitationStore accepts a guard which must serialize its callback with
// device ownership changes. Production uses the database guard below.
func NewInvitationStore(rdb *redis.Client, guard func(context.Context, string, func(uint) error) error) *InvitationService {
	return &InvitationService{rdb: rdb, guard: guard}
}

func NewInvitationService(rdb *redis.Client, devices *DeviceService) *InvitationService {
	// Serialize the owner check and Redis operation against binding changes.
	s := NewInvitationStore(rdb, func(ctx context.Context, id string, operation func(uint) error) error {
		return devices.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
			var d models.Device
			err := tx.Clauses(lockForUpdate()).Select("user_id").Where("device_id = ?", id).First(&d).Error
			if err != nil {
				return err
			}
			if d.UserID == nil || *d.UserID == 0 {
				return ErrDeviceNotOwned
			}
			return operation(*d.UserID)
		})
	})
	devices.invitations = s
	return s
}

func inviteIndex(device string) string   { return "qd:invitations:" + device }
func inviteKey(device, id string) string { return inviteIndex(device) + ":" + id }
func invitationID(code string) string {
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:])
}

func (s *InvitationService) Create(ctx context.Context, device string, uid uint, options InvitationOptions) (Invitation, error) {
	var result Invitation
	if options.MaxUses < 1 || options.MaxUses > 20 {
		return result, ErrInvalidInvitation
	}
	switch options.ExpiresIn {
	case 300, 1800, 3600, 86400:
	default:
		return result, ErrInvalidInvitation
	}
	switch options.Role {
	case "view", "control", "file":
	default:
		return result, ErrInvalidInvitation
	}
	err := s.guard(ctx, device, func(owner uint) error {
		if owner != uid {
			return ErrDeviceNotOwned
		}
		var secret [13]byte
		if _, err := rand.Read(secret[:]); err != nil {
			return err
		}
		code := InvitationPrefix + hex.EncodeToString(secret[:])
		ttl := time.Duration(options.ExpiresIn) * time.Second
		result = Invitation{ID: invitationID(code), Code: code, Role: options.Role, ExpiresAt: time.Now().UTC().Add(ttl).Truncate(time.Second), MaxUses: options.MaxUses, Remaining: options.MaxUses}
		index, key := inviteIndex(device), inviteKey(device, result.ID)
		_, err := s.rdb.TxPipelined(ctx, func(p redis.Pipeliner) error {
			p.HSet(ctx, key, "owner", owner, "role", options.Role, "expires", result.ExpiresAt.Unix(), "limit", result.MaxUses, "remaining", result.Remaining)
			p.Expire(ctx, key, ttl)
			p.SAdd(ctx, index, result.ID)
			p.Expire(ctx, index, 24*time.Hour)
			return nil
		})
		return err
	})
	return result, err
}

func (s *InvitationService) List(ctx context.Context, device string, uid uint) ([]Invitation, error) {
	result := []Invitation{}
	err := s.guard(ctx, device, func(owner uint) error {
		if owner != uid {
			return ErrDeviceNotOwned
		}
		index := inviteIndex(device)
		ids, err := s.rdb.SMembers(ctx, index).Result()
		if err != nil {
			return err
		}
		p := s.rdb.Pipeline()
		rows := make([]*redis.MapStringStringCmd, len(ids))
		for i, id := range ids {
			rows[i] = p.HGetAll(ctx, inviteKey(device, id))
		}
		if _, err := p.Exec(ctx); err != nil {
			return err
		}
		for i, row := range rows {
			values := row.Val()
			if len(values) == 0 {
				p.SRem(ctx, index, ids[i])
				continue
			}
			if values["owner"] != fmt.Sprint(uid) {
				continue
			}
			expires, _ := strconv.ParseInt(values["expires"], 10, 64)
			max, _ := strconv.Atoi(values["limit"])
			remaining, _ := strconv.Atoi(values["remaining"])
			result = append(result, Invitation{ID: ids[i], Role: values["role"], ExpiresAt: time.Unix(expires, 0).UTC(), MaxUses: max, Remaining: remaining})
		}
		_, err = p.Exec(ctx)
		return err
	})
	sort.Slice(result, func(i, j int) bool { return result[i].ExpiresAt.Before(result[j].ExpiresAt) })
	return result, err
}

func (s *InvitationService) Revoke(ctx context.Context, device string, uid uint, id string) error {
	return s.guard(ctx, device, func(owner uint) error {
		if owner != uid {
			return ErrDeviceNotOwned
		}
		if decoded, err := hex.DecodeString(id); err != nil || len(decoded) != sha256.Size {
			return ErrInvalidInvitation
		}
		_, err := s.rdb.TxPipelined(ctx, func(p redis.Pipeliner) error {
			p.Del(ctx, inviteKey(device, id))
			p.SRem(ctx, inviteIndex(device), id)
			return nil
		})
		return err
	})
}

// Invoked under the device row lock before a *new* binding. The prior
// owner's codes must not reappear even if the same person later rebinds.
func (s *InvitationService) invalidate(ctx context.Context, device string) error {
	ids, err := s.rdb.SMembers(ctx, inviteIndex(device)).Result()
	if err != nil {
		return err
	}
	keys := []string{inviteIndex(device)}
	for _, id := range ids {
		keys = append(keys, inviteKey(device, id))
	}
	return s.rdb.Del(ctx, keys...).Err()
}

func (s *InvitationService) Resolve(ctx context.Context, device, code string) (*InvitationGrant, error) {
	id := invitationID(code)
	var grant *InvitationGrant
	err := s.guard(ctx, device, func(owner uint) error {
		values, err := s.rdb.HGetAll(ctx, inviteKey(device, id)).Result()
		if err != nil {
			return err
		}
		remaining, _ := strconv.Atoi(values["remaining"])
		if remaining <= 0 || values["owner"] != fmt.Sprint(owner) {
			return ErrInvalidInvitation
		}
		h := hmac.New(sha256.New, []byte(device))
		h.Write([]byte(device + code))
		grant = &InvitationGrant{ID: id, Owner: owner, Role: values["role"], Verifier: hex.EncodeToString(h.Sum(nil))}
		return nil
	})
	if errors.Is(err, ErrDeviceNotOwned) {
		return nil, ErrInvalidInvitation
	}
	return grant, err
}

var consumeInvitation = redis.NewScript(`
  if redis.call('HGET', KEYS[1], 'owner') ~= ARGV[1] or
     redis.call('HGET', KEYS[1], 'role') ~= ARGV[2] or
     tonumber(redis.call('HGET', KEYS[1], 'remaining') or '0') <= 0 then return 0 end
  redis.call('HINCRBY', KEYS[1], 'remaining', -1)
  return 1`)

func (s *InvitationService) Consume(ctx context.Context, device string, grant InvitationGrant) error {
	return s.guard(ctx, device, func(owner uint) error {
		if owner != grant.Owner {
			return ErrInvalidInvitation
		}
		n, err := consumeInvitation.Run(ctx, s.rdb, []string{inviteKey(device, grant.ID)}, fmt.Sprint(owner), grant.Role).Int()
		if err != nil {
			return err
		}
		if n != 1 {
			return ErrInvalidInvitation
		}
		return nil
	})
}
