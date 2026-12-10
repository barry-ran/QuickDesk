package host

import (
	"encoding/json"
	"log"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"
)

// Signaling maintains the /v1/realtime/signal WebSocket as role=host,
// answers jingle session-initiate from clients, and drives WebRTC sessions.
type Signaling struct {
	api       *APIClient
	state     *HostState
	stop      chan struct{}
	mu        sync.Mutex
	conn      *websocket.Conn
	sess      *Session // current WebRTC session (nil when idle)
	accessCode string  // SPAKE2 shared secret material, set by the embedding Host
	onOnline  func(bool)
}

func NewSignaling(api *APIClient, s *HostState) *Signaling {
	return &Signaling{api: api, state: s, stop: make(chan struct{})}
}

// SetAccessCode sets the access code used for SPAKE2 session auth.
func (s *Signaling) SetAccessCode(code string) {
	s.mu.Lock()
	s.accessCode = code
	s.mu.Unlock()
}

// Online reports whether the signaling WebSocket is currently connected.
func (s *Signaling) Online() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn != nil
}

// OnOnlineChange registers a callback invoked on every connect/disconnect
// transition of the signaling WebSocket.
func (s *Signaling) OnOnlineChange(fn func(bool)) {
	s.mu.Lock()
	s.onOnline = fn
	s.mu.Unlock()
}

func (s *Signaling) Stop() {
	select {
	case <-s.stop:
	default:
		close(s.stop)
	}
	s.mu.Lock()
	if s.conn != nil {
		_ = s.conn.Close()
	}
	s.mu.Unlock()
}

// Run connects and reconnects the signal WebSocket until Stop.
func (s *Signaling) Run() error {
	wsURL := httpToWS(s.api.baseURL) + "/v1/realtime/signal"
	backoff := time.Second
	for {
		select {
		case <-s.stop:
			return nil
		default:
		}
		if err := s.connectOnce(wsURL); err != nil {
			log.Printf("[signal] %v; retry in %v", err, backoff)
			select {
			case <-time.After(backoff):
			case <-s.stop:
				return nil
			}
			if backoff < 30*time.Second {
				backoff *= 2
			}
			continue
		}
		backoff = time.Second
	}
}

func (s *Signaling) connectOnce(wsURL string) error {
	// A new signal WebSocket means a new signaling session; the previous
	// WebRTC session object is stale (its pc may be closed) — drop it so
	// the next jingle creates a fresh Session.
	s.mu.Lock()
	s.sess = nil
	s.mu.Unlock()

	tok, err := s.api.SignalToken(s.state.DeviceID, s.state.DeviceSecret)
	if err != nil {
		return fmtErr("signal-token: %v", err)
	}

	conn, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		return fmtErr("dial: %v", err)
	}
	s.mu.Lock()
	s.conn = conn
	onOnline := s.onOnline
	s.mu.Unlock()
	if onOnline != nil {
		onOnline(true)
	}
	defer func() {
		s.mu.Lock()
		s.conn = nil
		s.mu.Unlock()
		conn.Close()
		if onOnline != nil {
			onOnline(false)
		}
	}()

	// First frame within 5s: auth as host.
	authFrame, _ := json.Marshal(map[string]string{
		"type":         "auth",
		"signal_token": tok.SignalToken,
		"role":         "host",
		"device_id":    s.state.DeviceID,
	})
	if err := conn.WriteMessage(websocket.TextMessage, authFrame); err != nil {
		return fmtErr("auth send: %v", err)
	}
	var resp struct {
		Type      string `json:"type"`
		SessionID string `json:"session_id"`
		Code      string `json:"code"`
		Detail    string `json:"detail"`
	}
	if err := conn.ReadJSON(&resp); err != nil {
		return fmtErr("auth read: %v", err)
	}
	if resp.Type != "auth_ok" {
		return fmtErr("auth failed: %s %s %s", resp.Type, resp.Code, resp.Detail)
	}
	log.Printf("[signal] authenticated, session=%s", resp.SessionID)

	return s.readLoop(conn)
}

// readLoop dispatches incoming frames: JSON control frames and
// {client_id, payload:"<jingle xml>"} envelopes from clients.
func (s *Signaling) readLoop(conn *websocket.Conn) error {
	for {
		select {
		case <-s.stop:
			return nil
		default:
		}
		_, data, err := conn.ReadMessage()
		if err != nil {
			return fmtErr("read: %v", err)
		}
		var env struct {
			Type     string `json:"type"`
			Code     string `json:"code"`
			ClientID string `json:"client_id"`
			Payload  string `json:"payload"`
		}
		if err := json.Unmarshal(data, &env); err != nil {
			log.Printf("[signal] bad frame: %v", err)
			continue
		}
		switch env.Type {
		case "ping":
			s.sendJSON(conn, map[string]string{"type": "pong"})
		case "pong":
			// ignore
		case "error":
			log.Printf("[signal] server error: %s %s", env.Code, env.Payload)
		case "":
			if env.ClientID != "" && env.Payload != "" {
				s.handleJingle(conn, env.ClientID, env.Payload)
			}
		}
	}
}

func (s *Signaling) sendJSON(conn *websocket.Conn, v any) {
	b, _ := json.Marshal(v)
	s.mu.Lock()
	defer s.mu.Unlock()
	_ = conn.WriteMessage(websocket.TextMessage, b)
}

// handleJingle processes one jingle iq payload from a client.
// Full SPAKE2/WebRTC negotiation lands in session.go (task #6).
func (s *Signaling) handleJingle(conn *websocket.Conn, clientID, payload string) {
	log.Printf("[signal] jingle from %s (len=%d):\n%s", clientID, len(payload), payload)
	if err := s.ensureSession(clientID); err != nil {
		log.Printf("[signal] session error: %v", err)
		return
	}
	connRef := conn
	s.sess.HandleIQ(func(payload string) {
		log.Printf("[signal] >>> send to %s (len=%d):\n%s", clientID, len(payload), payload)
		_ = connRef.WriteMessage(websocket.TextMessage, []byte(payload))
	}, s.state.DeviceID, clientID, payload)
}

func (s *Signaling) ensureSession(clientID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sess != nil {
		// A terminated session's pc is closed; reuse would fail
		// SetLocal/SetRemote with InvalidModificationError. Drop it.
		if st := s.sess.pc.ConnectionState(); st == webrtc.PeerConnectionStateClosed {
			s.sess = nil
		}
	}
	if s.sess == nil {
		sess, err := NewSession(s.state.DeviceID, s.accessCode, clientID)
		if err != nil {
			return err
		}
		s.sess = sess
	}
	return nil
}

func httpToWS(u string) string {
	return replaceScheme(u, "http://", "ws://", "https://", "wss://")
}
func wsToHTTP(u string) string {
	return replaceScheme(u, "ws://", "http://", "wss://", "https://")
}
func replaceScheme(u, from, to, from2, to2 string) string {
	if len(u) >= len(from) && u[:len(from)] == from {
		return to + u[len(from):]
	}
	if len(u) >= len(from2) && u[:len(from2)] == from2 {
		return to2 + u[len(from2):]
	}
	return u
}
