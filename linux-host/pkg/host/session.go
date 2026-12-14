package host

import (
	"crypto/rand"
	"encoding/hex"
	"log"
	"strconv"
	"strings"
	"sync"

	"github.com/pion/webrtc/v4"
)

// Session is one client connection: WebRTC peer + jingle + SPAKE2 state.
//
// Auth flow (host = SPAKE2 Bob; see spake2.go and spake2.js spec):
//  1. client session-initiate  {supported-methods="spake2_curve25519"} + SDP offer
//  2. host -> IQ result
//  3. host session-accept {method, certificate, spake-message(S*), verification-hash}
//  4. client session-info {spake-message(T*), verification-hash}
//  5. host verifies client vhash, sends IQ result; auth done.
type Session struct {
	deviceID string
	clientID string

	pc  *webrtc.PeerConnection
	sid string

	spake     *SPAKE2
	certB64   string
	accepted  bool // session-accept sent
	authDone  bool

	mu           sync.Mutex
	pendingICE   []ICECandidateWire // client ICE before remote desc set
	localCandBuf []ICECandidateWire // host ICE before auth completes (client buffers too)
	capture      *ScreenCapture     // ffmpeg x11grab → RTP → track (started on accept)
	videoTrack   *webrtc.TrackLocalStaticRTP
	injector     *Injector // xdotool-backed input injection
	accessCode   string             // set by the embedding Host before signaling starts
}

func newReqID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func NewSession(deviceID, accessCode, clientID string) (*Session, error) {
	pc, err := webrtc.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return nil, err
	}
	s := &Session{deviceID: deviceID, clientID: clientID, pc: pc, accessCode: accessCode}

	// Real video track: VP8 (matches the ffmpeg libvpx encoder in capture.go).
	videoTrack, err := webrtc.NewTrackLocalStaticRTP(
		webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeVP8},
		"quickdesk-video", "quickdesk-screen")
	if err != nil {
		return nil, err
	}
	if _, err := pc.AddTrack(videoTrack); err != nil {
		return nil, err
	}
	s.capture = NewScreenCapture("")
	s.videoTrack = videoTrack
	s.injector = NewInjector("")
	// NOTE: do NOT create an "event" DataChannel here. The client creates
	// its own 'event' channel pre-offer (session.js:300-305); creating a
	// same-labeled channel on the host negotiates TWO SCTP streams with the
	// same label and input events get lost on the wrong one. All wiring
	// happens in pc.OnDataChannel below.
	// Closed-source client declares control/event as "mux-stream" (v3/v2):
	// all channels multiplexed over ONE SCTP DataChannel. We declare the same
	// and create a "mux" channel; its inbound bytes are logged so the
	// multiplexing frame format can be reverse-engineered from traffic.
	if mux, err := pc.CreateDataChannel("mux", nil); err == nil {
		mux.OnOpen(func() { log.Printf("[session] mux channel open") })
		mux.OnMessage(func(m webrtc.DataChannelMessage) {
			log.Printf("[mux] rx %d bytes: %x", len(m.Data), m.Data[:min(64, len(m.Data))])
		})
	}

	pc.OnDataChannel(func(ch *webrtc.DataChannel) {
		log.Printf("[session] datachannel from client: %s", ch.Label())
		switch ch.Label() {
		case "mux":
			ch.OnMessage(func(m webrtc.DataChannelMessage) {
				log.Printf("[mux-cl] rx %d bytes: %x", len(m.Data), m.Data[:min(64, len(m.Data))])
			})
		case "event":
			ch.OnMessage(func(m webrtc.DataChannelMessage) {
				log.Printf("[event] msg %d bytes: %x", len(m.Data), m.Data[:min(16, len(m.Data))])
				if err := s.injector.HandleEventMessage(m.Data); err != nil {
					log.Printf("[event] inject: %v", err)
				}
			})
		}
	})

	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		j := c.ToJSON()
		s.mu.Lock()
		// Buffer host candidates until auth done — client buffers incoming
		// ICE before authenticated (session.js:371-375).
		s.localCandBuf = append(s.localCandBuf, ICECandidateWire{
			Mid: derefStr(j.SDPMid, "0"), MidIdx: derefU16(j.SDPMLineIndex), CandSDP: j.Candidate,
		})
		s.mu.Unlock()
	})
	pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
		log.Printf("[session] peer state: %s", st)
	})
	return s, nil
}

func derefStr(p *string, d string) string { if p == nil || *p == "" { return d }; return *p }
func derefU16(p *uint16) string { if p == nil { return "0" }; return strconv.FormatUint(uint64(*p), 10) }

// handleEventMessage decodes EventMessage protobuf from the event channel.
// Full parsing/injection lands in task #8; PoC logs raw length.
func handleEventMessage(data []byte) { log.Printf("[event] %d bytes", len(data)) }

// HandleIQ processes one raw jingle payload from a client.
func (s *Session) HandleIQ(send func(payload string), deviceID, clientID, payload string) {
	action := iqAction(payload)
	hostJID := HostJID(deviceID)
	clientJID := ClientJID(deviceID, clientID)

	switch action {
	case "session-initiate":
		s.onSessionInitiate(send, hostJID, clientJID, payload)
	case "transport-info":
		s.onTransportInfo(send, hostJID, clientJID, payload)
	case "session-info":
		s.onSessionInfo(send, hostJID, clientJID, payload)
	case "session-terminate":
		log.Printf("[session] terminated by client")
		s.Close()
	case "":
		// bare iq; echo result
		send(envelope(clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
	}
}

// onSessionInitiateHostOffer: closed-source client flow — the HOST creates
// the SDP offer and sends it in session-accept (type=offer); the client
// answers via transport-info (handled in onTransportInfo).
func (s *Session) onSessionInitiateHostOffer(send func(payload string), hostJID, clientJID, payload string) {
	log.Printf("[session] host-offer flow (no SDP in session-initiate)")
	if m := reSID.FindStringSubmatch(payload); len(m) > 1 {
		s.sid = m[1]
	}
	pw := SharedSecretHash(s.deviceID, s.accessCode)
	var err error
	s.spake, err = NewSPAKE2(RoleBob, pw, hostJID, clientJID)
	if err != nil {
		log.Printf("[session] spake2 init: %v", err)
		return
	}
	s.certB64 = b64encode(makeSelfSignedCert())

	offer, err := s.pc.CreateOffer(nil)
	if err != nil {
		log.Printf("[session] create offer: %v", err)
		return
	}
	if err := s.pc.SetLocalDescription(offer); err != nil {
		log.Printf("[session] set local offer: %v", err)
		return
	}

	sMsg := b64encode(s.spake.GenerateMessage())
	send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
	// session-accept carries ONLY the auth block; the SDP offer goes out via
	// transport-info (Chromium webrtc_transport.cc flow — the closed-source
	// client's session-initiate has an empty <web:transport/> expecting the
	// offer this way; inside session-accept it is never applied).
	send(envelope(s.clientID, buildSessionAcceptType(hostJID, clientJID, s.sid,
		sMsg, "", s.certB64, "", "")))
	send(envelope(s.clientID, buildTransportInfoSdpType(hostJID, clientJID, s.sid, offer.SDP, "offer")))
	s.accepted = true
	log.Printf("[session] session-accept + offer(transport-info) sent (sid=%s)", s.sid)

	s.mu.Lock()
	buf := s.localCandBuf
	s.localCandBuf = nil
	s.mu.Unlock()
	if len(buf) > 0 {
		send(envelope(s.clientID, buildTransportInfo(hostJID, clientJID, s.sid, buf)))
	}
}

// onSessionInitiate: parse SDP offer + sid, init SPAKE2(Bob), set remote,
// create answer, reply IQ-result then session-accept with auth fields.
func (s *Session) onSessionInitiate(send func(payload string), hostJID, clientJID, payload string) {
	if m := reSID.FindStringSubmatch(payload); len(m) > 1 {
		s.sid = m[1]
	}
	// Init SPAKE2 as Bob. Password = SharedSecretHash(device_id, access_code)
	// — PoC uses the state's access code (both sides know it).
	pw := SharedSecretHash(s.deviceID, s.accessCode)
	var err error
	s.spake, err = NewSPAKE2(RoleBob, pw, hostJID, clientJID)
	if err != nil {
		log.Printf("[session] spake2 init: %v", err)
		return
	}
	s.certB64 = b64encode(makeSelfSignedCert()) // client does not verify (spake2.js:432-435)

	// Extract the client SDP offer. The WebClient sends one; the closed-source
	// Windows client uses the Chromium host-offer flow (session-initiate has
	// an empty <web:transport/> and NO session-description) — the HOST then
	// creates the offer and the client answers via transport-info.
	offerSDP, offerErr := extractSDP(payload)
	if offerErr != nil {
		s.onSessionInitiateHostOffer(send, hostJID, clientJID, payload)
		return
	}
	if err := s.pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: offerSDP}); err != nil {
		log.Printf("[session] set remote offer: %v", err)
		return
	}

	// Our SPAKE2 message (S*) goes into session-accept. The host verification
	// hash requires auth_key (derived only after processing the client's T*),
	// so it is NOT included here — the JS client tolerates its absence
	// (spake2.js:467 MESSAGE_READY path).
	sMsg := b64encode(s.spake.GenerateMessage())

	answer, err := s.pc.CreateAnswer(nil)
	if err != nil {
		log.Printf("[session] create answer: %v", err)
		return
	}
	if err := s.pc.SetLocalDescription(answer); err != nil {
		log.Printf("[session] set local answer: %v", err)
		return
	}

	// 1) IQ result for the initiate.
	send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
	// 2) session-accept carrying ONLY the auth block (method+certificate+S*).
	//    The answer SDP goes out separately via transport-info, matching the
	//    Chromium flow the WebClient implements (session.js:600-641 creates
	//    the client-side "event" DataChannel in that branch).
	send(envelope(s.clientID, buildSessionAccept(hostJID, clientJID, s.sid,
		sMsg, "", s.certB64, "")))
	// 3) transport-info with the answer SDP (client also expects a signature
	//    attribute; the client does not verify it against auth_key in PoC).
	send(envelope(s.clientID, buildTransportInfoSdp(hostJID, clientJID, s.sid, answer.SDP)))
	s.accepted = true
	log.Printf("[session] session-accept + answer(transport-info) sent (sid=%s)", s.sid)

	// Start screen capture once media can flow (peer connection established).
	go func() {
		if err := s.capture.Start(s.videoTrack); err != nil {
			log.Printf("[session] capture start: %v", err)
		}
	}()

	// Flush buffered local ICE now that accept is out.
	s.mu.Lock()
	buf := s.localCandBuf
	s.localCandBuf = nil
	s.mu.Unlock()
	if len(buf) > 0 {
		send(envelope(s.clientID, buildTransportInfo(hostJID, clientJID, s.sid, buf)))
	}
}

// onTransportInfo: apply client ICE, and in the host-offer flow apply the
// client's SDP answer carried in transport-info (Chromium closed-source
// client sends the answer this way; session.js:600-629 mirrors it).
func (s *Session) onTransportInfo(send func(payload string), hostJID, clientJID, payload string) {
	send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))

	// Answer SDP (host-offer flow) takes precedence over ICE handling.
	if ansSDP, err := extractSDP(payload); err == nil && ansSDP != "" {
		if strings.Contains(payload, `type="answer"`) {
			if err := s.pc.SetRemoteDescription(webrtc.SessionDescription{
				Type: webrtc.SDPTypeAnswer, SDP: ansSDP,
			}); err != nil {
				log.Printf("[session] set remote answer: %v", err)
			} else {
				log.Printf("[session] remote answer applied from transport-info")
			}
			// any buffered ICE can now be flushed
			s.mu.Lock()
			pend := s.pendingICE
			s.pendingICE = nil
			s.mu.Unlock()
			for _, c := range pend {
				_ = s.pc.AddICECandidate(webrtc.ICECandidateInit{Candidate: c.CandSDP, SDPMid: &c.Mid})
			}
			return
		}
	}

	cands := parseTransportInfo(payload)
	s.mu.Lock()
	if s.pc.RemoteDescription() == nil || s.pc.RemoteDescription().SDP == "" {
		s.pendingICE = append(s.pendingICE, cands...)
		s.mu.Unlock()
		return
	}
	s.mu.Unlock()
	for _, c := range cands {
		if err := s.pc.AddICECandidate(webrtc.ICECandidateInit{
			Candidate: c.CandSDP, SDPMid: &c.Mid,
		}); err != nil {
			log.Printf("[session] add ICE: %v", err)
		}
	}
}

// onSessionInfo: client's SPAKE2 message T* + its verification hash.
// The closed-source client treats its session-info as a request: the host's
// SPAKE2 message + verification hash must come back as the iq RESULT
// (jingle_session.cc OnMessageResponse), not as a separate type="set".
func (s *Session) onSessionInfo(send func(payload string), hostJID, clientJID, payload string) {
	method, spakeMsgB64, vhashB64 := parseAuthFields(payload)
	if method != "" && method != "spake2_curve25519" {
		log.Printf("[session] unsupported auth method %q", method)
		send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
		return
	}

	if spakeMsgB64 != "" {
		// First exchange: process the client's T*, compute auth_key, verify
		// its hash, and reply with the host's S* + host vhash in the RESULT.
		remote, err := b64decode(spakeMsgB64)
		if err != nil {
			log.Printf("[session] bad spake message: %v", err)
			send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
			return
		}
		if err := s.spake.ProcessMessage(remote); err != nil {
			log.Printf("[session] spake2 process: %v", err)
			send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
			return
		}
		if vhashB64 != "" {
			got, derr := b64decode(vhashB64)
			if derr != nil || s.spake.VerifyPeerHash("client", got) != nil {
				log.Printf("[session] AUTH FAILED: verification hash mismatch")
				send(envelope(s.clientID, buildSessionTerminate(hostJID, clientJID, s.sid)))
				return
			}
		}
		s.authDone = true
		log.Printf("[session] AUTH OK (SPAKE2 complete)")

		hostVHash, herr := s.spake.VerificationHash("host")
		if herr != nil {
			log.Printf("[session] host vhash: %v", herr)
		}
		// 1) iq result acknowledging the client's session-info request
		//    (jingle_session.cc OnMessageResponse). Empty jingle body — the
		//    client treats its session-info as a request only.
		send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
		// 2) separate type=set session-info carrying the host verification
		//    hash ONLY — the host SPAKE2 message was already in
		//    session-accept, and Chromium rejects a duplicate
		//    <spake-message> (spake2_authenticator.cc:252). Authentication
		//    hangs DIRECTLY under <jingle> (jingle-builder.js:227-248).
		send(envelope(s.clientID, buildSessionInfoAuth(hostJID, clientJID, s.sid,
			"", b64encode(hostVHash))))

		// Flush pending client ICE buffered during auth.
		s.mu.Lock()
		pend := s.pendingICE
		s.pendingICE = nil
		s.mu.Unlock()
		for _, c := range pend {
			_ = s.pc.AddICECandidate(webrtc.ICECandidateInit{Candidate: c.CandSDP, SDPMid: &c.Mid})
		}

		// Flush any host candidates generated post-accept.
		s.mu.Lock()
		buf := s.localCandBuf
		s.localCandBuf = nil
		s.mu.Unlock()
		if len(buf) > 0 {
			send(envelope(s.clientID, buildTransportInfo(hostJID, clientJID, s.sid, buf)))
		}
		return
	}

	// Bare result/empty session-info (acknowledgement) — just echo result.
	send(envelope(s.clientID, buildIQResult(hostJID, clientJID, iqID(payload))))
}

func (s *Session) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.capture != nil {
		s.capture.Stop()
	}
	if s.pc != nil {
		_ = s.pc.Close()
	}
}

// extractSDP pulls the offer session-description text (HTML-unescaped).
func extractSDPOffer(payload string) (string, error) { return extractSDP(payload) }

// makeSelfSignedCert: PoC placeholder — DER bytes are opaque to the WebClient
// (it stores remoteCert without verification, spake2.js:432-435).
func makeSelfSignedCert() []byte {
	b := make([]byte, 64)
	_, _ = rand.Read(b)
	return b
}

func xmlEscapeSDP(sdp string) string { return xmlEscape(normalizeSDPNewlines(sdp)) }

func normalizeSDPNewlines(sdp string) string {
	s := strings.ReplaceAll(sdp, "\r\n", "\n")
	return strings.TrimRight(s, "\n") + "\n"
}
