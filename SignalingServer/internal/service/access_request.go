package service

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"strings"
	"time"
	"unicode"

	"github.com/redis/go-redis/v9"
	"quickdesk/signaling/internal/models"
)

var (
	ErrRequestExpired   = errors.New("request expired")
	ErrRequestsDisabled = errors.New("manual requests disabled")
	ErrRequestBusy      = errors.New("request already pending")
)

type ManualRequest struct {
	Name        string `json:"name" binding:"required,max=64"`
	Role        string `json:"role" binding:"required,oneof=control view file"`
	TrustDays   int    `json:"trust_days"`
	TrustID     string `json:"trust_id,omitempty"`
	TrustSecret string `json:"trust_secret,omitempty"`
}

// Keep submitted credentials out of both the host inbox and the Redis record.
// The field order also preserves the JSON used by the existing request CAS.
type AccessRequest struct {
	Name      string    `json:"name"`
	Role      string    `json:"role"`
	TrustDays int       `json:"trust_days"`
	ID        string    `json:"id"`
	IP        string    `json:"ip"`
	ExpiresAt time.Time `json:"expires_at"`
}
type requestRecord struct {
	AccessRequest
	Status     string
	SecretHash string
	Host       string
	Scope      string
	Previous   *previousTrust `json:"previous,omitempty"`
}
type PollResult struct {
	Status string `json:"status"`
	*AccessTicket
}

func validDays(n int) bool                 { return n == 0 || n == 1 || n == 7 || n == 30 }
func pendingKey(id string) string          { return "qd:access:pending:" + id }
func requestKey(id, request string) string { return "qd:access:approval:" + id + ":" + request }

var registerRequest = redis.NewScript(`
 if redis.call("EXISTS",KEYS[1])==1 then return 0 end
 if redis.call("EXISTS",KEYS[3])==1 or redis.call("EXISTS",KEYS[4])==1 then return -1 end
 redis.call("SET",KEYS[1],ARGV[1],"EX",60)
 redis.call("SET",KEYS[2],ARGV[2],"EX",60)
 redis.call("SET",KEYS[3],1,"EX",15)
 redis.call("SET",KEYS[4],1,"EX",5)
 return 1`)

func (a *DeviceAccess) Request(ctx context.Context, id, host, ip string, in ManualRequest) (AccessRequest, string, error) {
	var zero AccessRequest
	d, err := a.load(ctx, id)
	if err != nil {
		return zero, "", err
	}
	if !d.AllowRequests {
		return zero, "", ErrRequestsDisabled
	}
	in.Name = strings.TrimSpace(in.Name)
	if !validDays(in.TrustDays) || in.Name == "" || len([]rune(in.Name)) > 64 || strings.IndexFunc(in.Name, unicode.IsControl) >= 0 ||
		(in.Role != "view" && in.Role != "file" && in.Role != "control") {
		return zero, "", ErrAccessDenied
	}
	requestID, err := randToken()
	if err != nil {
		return zero, "", err
	}
	token, err := randToken()
	if err != nil {
		return zero, "", err
	}
	previous, err := a.previousTrust(ctx, d, in)
	if err != nil {
		return zero, "", err
	}
	row := AccessRequest{
		Name: in.Name, Role: in.Role, TrustDays: in.TrustDays,
		ID: requestID, IP: ip, ExpiresAt: time.Now().UTC().Add(time.Minute),
	}
	data, _ := json.Marshal(requestRecord{
		AccessRequest: row, Status: "pending", SecretHash: invitationID(token),
		Host: invitationID(host), Scope: accessScope(d), Previous: previous,
	})
	keys := []string{pendingKey(id), requestKey(id, requestID), "qd:access:device-ip:" + id + ":" + ip, "qd:access:device:" + id}
	n, err := registerRequest.Run(ctx, a.rdb, keys, requestID, data).Int()
	if err != nil {
		return zero, "", err
	}
	if n == 0 {
		return zero, "", ErrRequestBusy
	}
	if n < 0 {
		return zero, "", ErrAccessBusy
	}
	return row, token, nil
}

func (a *DeviceAccess) requestRecord(ctx context.Context, d *models.Device, host, id string) (requestRecord, error) {
	var row requestRecord
	if len(id) != 64 {
		return row, ErrRequestExpired
	}
	raw, err := a.rdb.Get(ctx, requestKey(d.DeviceID, id)).Bytes()
	if errors.Is(err, redis.Nil) {
		return row, ErrRequestExpired
	}
	if err != nil {
		return row, err
	}
	if json.Unmarshal(raw, &row) != nil || row.Host != invitationID(host) || row.Scope != accessScope(d) || !d.AllowRequests || !time.Now().Before(row.ExpiresAt) {
		return row, ErrRequestExpired
	}
	return row, nil
}

func (a *DeviceAccess) Pending(ctx context.Context, id, host string) ([]AccessRequest, error) {
	empty := []AccessRequest{}
	pending, err := a.rdb.Get(ctx, pendingKey(id)).Result()
	if errors.Is(err, redis.Nil) {
		return empty, nil
	}
	if err != nil {
		return nil, err
	}
	d, err := a.load(ctx, id)
	if err != nil {
		return nil, err
	}
	row, err := a.requestRecord(ctx, d, host, pending)
	if errors.Is(err, ErrRequestExpired) {
		return empty, nil
	}
	if err != nil {
		return nil, err
	}
	if row.Status != "pending" {
		return empty, nil
	}
	return []AccessRequest{row.AccessRequest}, nil
}

// A decision, cancellation and first Jingle claim race on one short-lived
// compare-and-swap record. No state transition may prolong the deadline.
var transitionRequest = redis.NewScript(`
 if redis.call('GET',KEYS[1])~=ARGV[1] then return 0 end
 local ttl=redis.call('PTTL',KEYS[1])
 if ttl<=0 then return 0 end
 if ARGV[2]=='' then redis.call('DEL',KEYS[1])
 else redis.call('SET',KEYS[1],ARGV[2],'PX',ttl) end
 if redis.call('GET',KEYS[2])==ARGV[3] then redis.call('DEL',KEYS[2]) end
 return 1`)

func (a *DeviceAccess) transition(ctx context.Context, id string, old requestRecord, next *requestRecord) error {
	before, _ := json.Marshal(old)
	after := ""
	if next != nil {
		data, _ := json.Marshal(next)
		after = string(data)
	}
	n, err := transitionRequest.Run(ctx, a.rdb, []string{requestKey(id, old.ID), pendingKey(id)}, before, after, old.ID).Int()
	if err != nil {
		return err
	}
	if n != 1 {
		return ErrRequestExpired
	}
	return nil
}
func (a *DeviceAccess) Decide(ctx context.Context, id, host, requestID string, allow bool, days int) error {
	d, err := a.load(ctx, id)
	if err != nil {
		return err
	}
	row, err := a.requestRecord(ctx, d, host, requestID)
	if err != nil {
		return err
	}
	if row.Status != "pending" {
		return ErrRequestExpired
	}
	if !validDays(days) || days > row.TrustDays {
		return ErrAccessDenied
	}
	next := row
	next.Status = "denied"
	next.TrustDays = 0
	if allow {
		next.Status = "approved"
		next.TrustDays = days
	}
	return a.transition(ctx, id, row, &next)
}
func (a *DeviceAccess) Poll(ctx context.Context, tokens *TokenService, id, host, requestID, token string, cancel bool) (PollResult, error) {
	var result PollResult
	d, err := a.load(ctx, id)
	if err != nil {
		return result, err
	}
	row, err := a.requestRecord(ctx, d, host, requestID)
	if err != nil {
		return result, err
	}
	if subtle.ConstantTimeCompare([]byte(row.SecretHash), []byte(invitationID(token))) != 1 {
		return result, ErrRequestExpired
	}
	if cancel {
		return result, a.transition(ctx, id, row, nil)
	}
	result.Status = row.Status
	if row.Status == "claimed" {
		return result, ErrRequestExpired
	}
	if row.Status != "approved" {
		return result, nil
	}
	next := row
	next.Status = "claimed"
	if err := a.transition(ctx, id, row, &next); err != nil {
		return result, err
	}
	ticket, err := a.Issue(ctx, tokens, d, host, row.Role, AccessProof{Method: "manual", Request: requestID})
	if err != nil {
		return result, err
	}
	result.AccessTicket = &ticket
	ticket.Trust, err = a.prepareTrust(ctx, d, next)
	if err != nil {
		return PollResult{}, err
	}
	return result, nil
}
func (a *DeviceAccess) consumeApproval(ctx context.Context, d *models.Device, host string, proof AccessProof) error {
	row, err := a.requestRecord(ctx, d, host, proof.Request)
	if err != nil {
		return err
	}
	if row.Status != "claimed" {
		return ErrAccessDenied
	}
	if err := a.transition(ctx, d.DeviceID, row, nil); err != nil {
		return err
	}
	return a.activateTrust(ctx, d, row)
}
