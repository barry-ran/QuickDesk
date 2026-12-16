package service

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"
	"golang.org/x/crypto/bcrypt"
	"gorm.io/gorm"
	"quickdesk/signaling/internal/models"
)

var (
	ErrCodeDisabled = errors.New("ordinary access code disabled")
	ErrAccessDenied = errors.New("access denied")
	ErrWeakPassword = errors.New("invalid security password")
	ErrAccessBusy   = errors.New("too many password checks")
)

// AccessProof has no reusable password, user token or temporary session code.
type AccessProof struct {
	TrustID  string `json:"trust_id,omitempty"`
	Family   string `json:"family,omitempty"`
	Request  string `json:"request,omitempty"`
	Method   string `json:"method"`
	Scope    string `json:"scope"`
	Host     string `json:"host"`
	Deadline int64  `json:"deadline"`
}
type AccessSettings struct {
	LegacyAccount bool `json:"-"`
	PasswordSet   bool `json:"password_set"`
	AllowRequests bool `json:"allow_requests"`
	CodeEnabled   bool `json:"access_code_enabled"`
}
type AccessUpdate struct {
	AccountID     *uint   `json:"account_id"`
	Password      *string `json:"password"`
	AllowRequests *bool   `json:"allow_requests"`
	CodeEnabled   *bool   `json:"access_code_enabled"`
}
type DeviceAccess struct {
	rdb  *redis.Client
	load func(context.Context, string) (*models.Device, error)
	edit func(context.Context, string, func(*models.Device) error) error
}

// NewAccessStore couples the short-lived tickets to a persistent device policy.
// edit must lock the row and commit only when the callback returns nil.
func NewAccessStore(rdb *redis.Client, load func(context.Context, string) (*models.Device, error), edit func(context.Context, string, func(*models.Device) error) error) *DeviceAccess {
	return &DeviceAccess{rdb: rdb, load: load, edit: edit}
}
func NewDeviceAccess(rdb *redis.Client, devices *DeviceService) *DeviceAccess {
	return NewAccessStore(rdb, devices.GetByDeviceID, func(ctx context.Context, id string, fn func(*models.Device) error) error {
		return devices.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
			var device models.Device
			if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", id).First(&device).Error; err != nil {
				return err
			}
			if err := fn(&device); err != nil {
				return err
			}
			return tx.Save(&device).Error
		})
	})
}
func configuration(d *models.Device) AccessSettings {
	// Legacy re-login rotates AccessEpoch too. Only proof or an authenticated
	// V2 policy update permanently retires compatibility for that binding.
	legacy := accountID(d) != 0 && d.LoggedIn && !d.AccessUpgraded && d.VerifiedOwner == 0 &&
		!d.AllowRequests && !d.AccessCodeDisabled && d.AccessCode != "" && d.SecurityHash == ""
	return AccessSettings{PasswordSet: d.SecurityHash != "", AllowRequests: d.AllowRequests,
		CodeEnabled: !d.AccessCodeDisabled, LegacyAccount: legacy}
}
func (a *DeviceAccess) Settings(ctx context.Context, id string) (AccessSettings, error) {
	d, err := a.load(ctx, id)
	if err != nil {
		return AccessSettings{}, err
	}
	return configuration(d), nil
}
func safePassword(value string) bool {
	if strings.HasPrefix(value, "QDI1-") || strings.HasPrefix(value, "QDL1-") || strings.HasPrefix(value, "QDT1-") {
		return false
	}
	if len(value) < 10 || len(value) > 72 || !utf8.ValidString(value) {
		return false
	}
	var digit, letter bool
	for _, r := range value {
		if unicode.IsControl(r) {
			return false
		}
		digit = digit || unicode.IsDigit(r)
		letter = letter || unicode.IsLetter(r)
	}
	return digit && letter
}

var passwordSlots = make(chan struct{}, 4)

func (a *DeviceAccess) Update(ctx context.Context, id string, in AccessUpdate) (AccessSettings, error) {
	var result AccessSettings
	var hash []byte
	if in.Password != nil && *in.Password != "" {
		if !safePassword(*in.Password) {
			return result, ErrWeakPassword
		}
		select {
		case passwordSlots <- struct{}{}:
			defer func() { <-passwordSlots }()
		default:
			return result, ErrAccessBusy
		}
		var err error
		hash, err = bcrypt.GenerateFromPassword([]byte(*in.Password), bcrypt.DefaultCost)
		if err != nil {
			return result, err
		}
	}
	err := a.edit(ctx, id, func(d *models.Device) error {
		before := configuration(d)
		if in.AccountID != nil {
			if *in.AccountID != 0 && (*in.AccountID != accountID(d) || !d.LoggedIn) {
				return ErrDeviceNotOwned
			}
			if *in.AccountID != d.VerifiedOwner {
				d.AccessEpoch = uuid.NewString()
			}
			d.VerifiedOwner = *in.AccountID
		}
		if in.Password != nil {
			d.SecurityHash = string(hash)
		}
		if in.AllowRequests != nil {
			d.AllowRequests = *in.AllowRequests
		}
		if in.CodeEnabled != nil {
			d.AccessCodeDisabled = !*in.CodeEnabled
		}
		if in.AccountID != nil || in.Password != nil || in.CodeEnabled != nil || in.AllowRequests != nil {
			d.AccessUpgraded = true
		}
		result = configuration(d)
		if result != before || in.Password != nil {
			d.AccessEpoch = uuid.NewString()
		}
		return nil
	})
	return result, err
}
func accountID(d *models.Device) uint {
	if d.UserID == nil {
		return 0
	}
	return *d.UserID
}
func accessScope(d *models.Device) string {
	return invitationID(fmt.Sprintf("%d/%s/%d/%t/%d/%s", d.ID, d.DeviceID, accountID(d), d.LoggedIn, d.VerifiedOwner, d.AccessEpoch))
}
func (a *DeviceAccess) Password(ctx context.Context, id, secret string) (*models.Device, error) {
	d, err := a.load(ctx, id)
	if err != nil {
		return nil, err
	}
	if d.SecurityHash == "" || !safePassword(secret) {
		return nil, ErrAccessDenied
	}
	select {
	case passwordSlots <- struct{}{}:
		defer func() { <-passwordSlots }()
	default:
		return nil, ErrAccessBusy
	}
	if bcrypt.CompareHashAndPassword([]byte(d.SecurityHash), []byte(secret)) != nil {
		return nil, ErrAccessDenied
	}
	return d, nil
}

type AccessTicket struct {
	Trust       *TrustCredential `json:"trust,omitempty"`
	SessionCode string           `json:"session_code"`
	SignalToken string           `json:"signal_token"`
	InviteRole  string           `json:"invite_role"`
	ExpiresAt   time.Time        `json:"expires_at"`
}

func (a *DeviceAccess) Issue(ctx context.Context, tokens *TokenService, d *models.Device, host, role string, proof AccessProof) (AccessTicket, error) {
	var ticket AccessTicket
	if host == "" || (role != "control" && role != "view" && role != "file") {
		return ticket, ErrAccessDenied
	}
	var secret [13]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return ticket, err
	}
	code := InvitationPrefix + hex.EncodeToString(secret[:])
	proof.Host = invitationID(host)
	proof.Scope = accessScope(d)
	proof.Deadline = time.Now().Add(ClientSignalTokenTTL).Unix()
	mac := hmac.New(sha256.New, []byte(d.DeviceID))
	mac.Write([]byte(d.DeviceID + code))
	grant := &InvitationGrant{ID: invitationID(code), Owner: accountID(d), Role: role,
		Verifier: hex.EncodeToString(mac.Sum(nil)), Access: &proof}
	token, expires, err := tokens.IssueSignalToken(ctx, SignalTokenPayload{DeviceID: d.DeviceID, Role: SignalRoleClient, Invitation: grant})
	if err != nil {
		return ticket, err
	}
	return AccessTicket{SessionCode: code, SignalToken: token, InviteRole: role, ExpiresAt: expires}, nil
}
func (a *DeviceAccess) Check(ctx context.Context, id, host string, grant *InvitationGrant) error {
	proof := grant.Access
	if proof == nil || proof.Deadline <= time.Now().Unix() || host == "" || proof.Host != invitationID(host) {
		return ErrAccessDenied
	}
	d, err := a.load(ctx, id)
	if err != nil {
		return err
	}
	if proof.Scope != accessScope(d) {
		return ErrAccessDenied
	}
	switch proof.Method {
	case "trusted":
		return a.checkTrusted(ctx, d, proof.TrustID, grant.Role)
	case "account":
		if grant.Owner != 0 && grant.Owner == accountID(d) && d.LoggedIn && d.VerifiedOwner == grant.Owner && proof.Family != "" {
			tokens := NewTokenService(a.rdb)
			active, err := a.rdb.Exists(ctx, tokens.familyKey(ScopeUser, proof.Family)).Result()
			if err == nil && active == 1 {
				return nil
			}
		}
	case "manual":
		return a.consumeApproval(ctx, d, host, *proof)
	case "password":
		if d.SecurityHash != "" {
			return nil
		}
	}
	return ErrAccessDenied
}

func (a *DeviceAccess) Account(ctx context.Context, id string, user uint) (*models.Device, error) {
	d, err := a.load(ctx, id)
	if err != nil {
		return nil, err
	}
	if user == 0 || accountID(d) != user || !d.LoggedIn || d.VerifiedOwner != user {
		return nil, ErrDeviceNotOwned
	}
	return d, nil
}
