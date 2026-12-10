package host

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// APIClient talks to the QuickDesk signaling server REST API.
type APIClient struct {
	baseURL string // http(s)://host:port, no trailing slash
	apiKey  string
	http    *http.Client
}

func NewAPIClient(serverURL, apiKey string) *APIClient {
	base := strings.Replace(strings.Replace(serverURL, "ws://", "http://", 1), "wss://", "https://", 1)
	base = strings.TrimRight(base, "/")
	return &APIClient{baseURL: base, apiKey: apiKey, http: &http.Client{Timeout: 15 * time.Second}}
}

func (a *APIClient) do(method, path, bearer string, body any, out any) error {
	var rd io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return err
		}
		rd = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, a.baseURL+path, rd)
	if err != nil {
		return err
	}
	req.Header.Set("X-API-Key", a.apiKey)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := a.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	if resp.StatusCode >= 300 {
		return fmt.Errorf("%s %s: HTTP %d: %s", method, path, resp.StatusCode, string(data))
	}
	if out != nil && len(data) > 0 {
		if err := json.Unmarshal(data, out); err != nil {
			return fmt.Errorf("decode %s: %v (%s)", path, err, string(data))
		}
	}
	return nil
}

// --- Provisioning ---

type ProvisionRequest struct {
	DeviceUUID         string `json:"device_uuid"`
	MachineFingerprint string `json:"machine_fingerprint"`
	OS                 string `json:"os"`
	OSVersion          string `json:"os_version"`
	AppVersion         string `json:"app_version"`
}

type ProvisionResponse struct {
	DeviceID     string `json:"device_id"`
	DeviceSecret string `json:"device_secret"`
	IsNew        bool   `json:"is_new"`
}

func (a *APIClient) Provision(os string) (*ProvisionResponse, error) {
	uuid := randomHex(16)
	fp := randomHex(16)
	req := ProvisionRequest{
		DeviceUUID:         uuid,
		MachineFingerprint: fp,
		OS:                 os,
		OSVersion:          "linux",
		AppVersion:         "1.0.0-poc",
	}
	var resp ProvisionResponse
	if err := a.do("POST", "/v1/devices:provision", "", req, &resp); err != nil {
		return nil, err
	}
	return &resp, nil
}

// --- Heartbeat ---

type HeartbeatResponse struct {
	ServerTime                 string `json:"server_time"` // RFC3339
	TurnConfigVersion          int    `json:"turn_config_version"`
	SuggestedHeartbeatInterval int    `json:"suggested_heartbeat_interval_sec"`
}

func (a *APIClient) Heartbeat(deviceID, deviceSecret string) (*HeartbeatResponse, error) {
	var resp HeartbeatResponse
	err := a.do("POST", "/v1/devices/"+url.PathEscape(deviceID)+"/heartbeat", deviceSecret,
		map[string]string{"app_version": "1.0.0-poc", "os": "linux", "os_version": "linux"}, &resp)
	return &resp, err
}

// --- Signal token (5 min TTL, consumed by first WS frame) ---

type SignalTokenResponse struct {
	SignalToken string `json:"signal_token"`
	ExpiresAt   string `json:"expires_at"` // RFC3339
}

func (a *APIClient) SignalToken(deviceID, deviceSecret string) (*SignalTokenResponse, error) {
	var resp SignalTokenResponse
	err := a.do("POST", "/v1/devices/"+url.PathEscape(deviceID)+"/signal-tokens", deviceSecret, nil, &resp)
	return &resp, err
}

// --- Access code ---

func (a *APIClient) SetAccessCode(deviceID, deviceSecret, code string) error {
	return a.do("PUT", "/v1/devices/"+url.PathEscape(deviceID)+"/access-code", deviceSecret,
		map[string]string{"access_code": code}, nil)
}

// --- Helpers ---

func randomHex(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func RandomAccessCode() string {
	b := make([]byte, 3)
	_, _ = rand.Read(b)
	return fmt.Sprintf("%06d", (int(b[0])<<16|int(b[1])<<8|int(b[2]))%1000000)
}
