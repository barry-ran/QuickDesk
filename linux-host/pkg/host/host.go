// Package host embeds the QuickDesk controlled-side engine: provisioning,
// heartbeat, signaling (jingle + SPAKE2), WebRTC screen streaming and input
// injection. GUI shells (tray apps, services) drive it via Host.Start/Stop
// and observe state changes through the Status callback.
package host

import (
	"fmt"
	"log"
	"os"
	"path/filepath"
	"os/signal"
	"sync"
	"syscall"
)

// Options configures one Host instance.
type Options struct {
	ServerURL  string // signaling server base URL (http(s):// or ws(s)://)
	APIKey     string // signaling server API key
	StatePath  string // persistent device_id/device_secret state file
	AccessCode string // fixed access code; random one generated if empty
	LogDir     string // optional log directory ("" = stdout only)
}

// Status describes the host's externally visible state for UI display.
type Status struct {
	DeviceID   string
	AccessCode string
	Online     bool // signaling WebSocket connected
	Session    bool // an active remote session exists
}

// Host is the embeddable controlled-side engine.
type Host struct {
	opts Options

	mu       sync.Mutex
	state    *HostState
	api      *APIClient
	hb       *HeartbeatKeeper
	sig      *Signaling
	stopped  bool
	onStatus func(Status)
}

// New creates a Host with the given options. Does not connect yet.
func New(opts Options) *Host {
	return &Host{opts: opts}
}

// OnStatus registers a callback invoked whenever device identity or
// connectivity state changes (initial call happens during Start).
func (h *Host) OnStatus(fn func(Status)) {
	h.mu.Lock()
	h.onStatus = fn
	h.mu.Unlock()
}

func (h *Host) emit() {
	h.mu.Lock()
	fn := h.onStatus
	var st Status
	if h.state != nil {
		st.DeviceID = h.state.DeviceID
		st.AccessCode = h.state.AccessCode
	}
	if h.sig != nil {
		st.Online = h.sig.Online()
	}
	h.mu.Unlock()
	if fn != nil {
		fn(st)
	}
}

// Start provisions (or loads) the device identity, starts heartbeat and the
// signaling loop. Non-blocking; returns after identity is established.
func (h *Host) Start() error {
	h.mu.Lock()
	if h.stopped {
		h.mu.Unlock()
		return fmt.Errorf("host already stopped")
	}
	s := NewHostState(h.opts.StatePath)
	if dir := filepath.Dir(h.opts.StatePath); dir != "" {
		if err := os.MkdirAll(dir, 0700); err != nil {
			h.mu.Unlock()
			return fmt.Errorf("create state dir: %w", err)
		}
	}
	if err := s.Load(); err != nil {
		h.mu.Unlock()
		return fmt.Errorf("load state: %w", err)
	}
	api := NewAPIClient(h.opts.ServerURL, h.opts.APIKey)

	if s.DeviceID == "" {
		resp, err := api.Provision(ProbeOS())
		if err != nil {
			h.mu.Unlock()
			return fmt.Errorf("provision: %w", err)
		}
		s.DeviceID = resp.DeviceID
		s.DeviceSecret = resp.DeviceSecret
		if err := s.Save(); err != nil {
			h.mu.Unlock()
			return fmt.Errorf("save state: %w", err)
		}
		log.Printf("[host] provisioned new device: %s", s.DeviceID)
	}

	code := h.opts.AccessCode
	if code == "" {
		code = s.AccessCode
	}
	if code == "" {
		code = RandomAccessCode()
	}
	if err := api.SetAccessCode(s.DeviceID, s.DeviceSecret, code); err != nil {
		h.mu.Unlock()
		return fmt.Errorf("set access code: %w", err)
	}
	s.AccessCode = code
	_ = s.Save()

	h.state = s
	h.api = api
	h.mu.Unlock()
	log.Printf("[host] device_id=%s access_code=%s", s.DeviceID, code)

	h.hb = StartHeartbeat(api, s)

	sig := NewSignaling(api, s)
	sig.SetAccessCode(code)
	sig.OnOnlineChange(func(online bool) { h.emit() })
	h.mu.Lock()
	h.sig = sig
	h.mu.Unlock()
	go func() {
		if err := sig.Run(); err != nil {
			log.Printf("[host] signaling exited: %v", err)
		}
	}()

	h.emit()
	return nil
}

// WaitSignal blocks until SIGINT/SIGTERM (for headless service mode).
func WaitSignal() {
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit
}

// Stop shuts down heartbeat and signaling. Safe to call multiple times.
func (h *Host) Stop() {
	h.mu.Lock()
	if h.stopped {
		h.mu.Unlock()
		return
	}
	h.stopped = true
	hb, sig := h.hb, h.sig
	h.mu.Unlock()
	if hb != nil {
		hb.Stop()
	}
	if sig != nil {
		sig.Stop()
	}
	log.Println("[host] stopped")
}
