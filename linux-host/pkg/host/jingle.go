package host

// Jingle message building/parsing for the Chromium remoting dialect used by
// QuickDesk (see WebClient/js/signaling/jingle-builder.js).
//
// Envelope (signal WS): {"client_id":"...","payload":"<cli:iq ...>...</cli:iq>"}
// Namespaces: cli=jabber:client, jingle=urn:xmpp:jingle:1,
//             description/auth=google:remoting, transport=google:remoting:webrtc

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"regexp"
	"strings"
)

func jsonMarshal(v any) ([]byte, error) { return json.Marshal(v) }

// extractSDP pulls a session-description (offer or answer) text out of a
// jingle payload, HTML-unescaped.
func extractSDP(payload string) (string, error) {
	marker := `type="offer">`
	i := strings.Index(payload, marker)
	if i < 0 {
		marker = `type="answer">`
		i = strings.Index(payload, marker)
		if i < 0 {
			return "", fmt.Errorf("no session-description found")
		}
	}
	start := i + len(marker)
	end := strings.Index(payload[start:], "</session-description>")
	if end < 0 {
		return "", fmt.Errorf("unterminated session-description")
	}
	return xmlUnescape(payload[start : start+end]), nil
}

// HostJID / ClientJID follow session.js:93-96.
func HostJID(deviceID string) string {
	return deviceID + "@quickdesk.local/chromoting_ftl_quickdesk_host"
}

func ClientJID(deviceID, clientID string) string {
	return deviceID + "@quickdesk.local/chromoting_ftl_" + clientID
}

var (
	reIQID    = regexp.MustCompile(`<(?:cli:)?iq[^>]*\sid="([^"]+)"`)
	reFrom    = regexp.MustCompile(`<(?:cli:)?iq[^>]*\sfrom="([^"]+)"`)
	reAction  = regexp.MustCompile(`action="([^"]+)"`)
	reSID     = regexp.MustCompile(`<jingle[^>]*\ssid="([^"]+)"`)
	reInitiat = regexp.MustCompile(`initiator="([^"]+)"`)
	reCand    = regexp.MustCompile(`<candidate\s([^>]*)>([^<]*)</candidate>`)
	reAttr    = regexp.MustCompile(`(\w+)="([^"]*)"`)
)

// iqAction returns the jingle action of a payload ("" if none).
func iqAction(payload string) string {
	if m := reAction.FindStringSubmatch(payload); len(m) > 1 {
		return m[1]
	}
	return ""
}

// iqID returns the iq id attribute.
func iqID(payload string) string {
	if m := reIQID.FindStringSubmatch(payload); len(m) > 1 {
		return m[1]
	}
	return "unknown"
}

// extractAttr gets attr="value" from a tag-attribute string.
func extractAttr(attrs, name string) string {
	re := regexp.MustCompile(name + `="([^"]*)"`)
	if m := re.FindStringSubmatch(attrs); len(m) > 1 {
		return m[1]
	}
	return ""
}

// xmlEscape escapes text content going into XML.
func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;")
	return r.Replace(s)
}

// xmlUnescape reverses xmlEscape for text extracted from XML.
func xmlUnescape(s string) string {
	r := strings.NewReplacer("&lt;", "<", "&gt;", ">", "&quot;", `"`, "&apos;", "'", "&amp;", "&")
	return r.Replace(s)
}

// --- Incoming parsing ---

type ICECandidateWire struct {
	Mid     string
	MidIdx  string
	CandSDP string
}

// parseTransportInfo extracts ICE candidates from a transport-info payload.
func parseTransportInfo(payload string) []ICECandidateWire {
	var out []ICECandidateWire
	for _, m := range reCand.FindAllStringSubmatch(payload, -1) {
		attrs, content := m[1], strings.TrimSpace(m[2])
		out = append(out, ICECandidateWire{
			Mid:     extractAttr(attrs, "sdpMid"),
			MidIdx:  extractAttr(attrs, "sdpMLineIndex"),
			CandSDP: xmlUnescape(content),
		})
	}
	return out
}

// parseAuthFields pulls spake-message / verification-hash / method out of
// session-accept or session-info payloads. Tolerates namespace prefixes on
// the closed-source client's tags (e.g. <rem:spake-message>).
func parseAuthFields(payload string) (method, spakeMsg, vhash string) {
	re := regexp.MustCompile(`<(?:\w+:)?spake-message>([^<]*)</(?:\w+:)?spake-message>`)
	if m := re.FindStringSubmatch(payload); len(m) > 1 {
		spakeMsg = strings.TrimSpace(m[1])
	}
	re = regexp.MustCompile(`<(?:\w+:)?verification-hash>([^<]*)</(?:\w+:)?verification-hash>`)
	if m := re.FindStringSubmatch(payload); len(m) > 1 {
		vhash = strings.TrimSpace(m[1])
	}
	re = regexp.MustCompile(`method="([^"]+)"`)
	if m := re.FindStringSubmatch(payload); len(m) > 1 {
		method = m[1]
	}
	return
}

// --- Outgoing building ---

// buildIQResult echoes a set-type iq with type="result". from must be the
// host JID and to the client JID — the closed-source client validates the
// response's from against the host JID (iq_sender.cc:125) and drops
// responses with an empty/invalid JID.
func buildIQResult(hostJID, clientJID, id string) string {
	return fmt.Sprintf(`<iq xmlns="jabber:client" to="%s" from="%s" type="result" id="%s"><jingle xmlns="urn:xmpp:jingle:1"/></iq>`,
		xmlEscape(clientJID), xmlEscape(hostJID), xmlEscape(id))
}

func envelope(clientID, payload string) string {
	return `{"client_id":` + jsonString(clientID) + `,"payload":` + jsonString(payload) + `}`
}

func jsonString(s string) string {
	// minimal JSON string encoding
	b, _ := jsonMarshal(s)
	return string(b)
}

// buildSessionAccept: description(auth: method+certificate+spake-message+verification-hash)
// + transport(answer SDP). Per jingle-builder.js:91-133/141-179 and the
// client parser jingle-parser.js:17-59.
func buildSessionAccept(hostJID, clientJID, sid, spakeMsgB64, vhashB64, certB64, answerSDP string) string {
	var b strings.Builder
	b.WriteString(`<cli:iq xmlns:cli="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="set" id="qd-accept-1">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="session-accept" sid="` + xmlEscape(sid) + `" responder="` + xmlEscape(hostJID) + `">`)
	b.WriteString(`<content name="chromoting" creator="initiator">`)
	b.WriteString(`<description xmlns="google:remoting">`)
	b.WriteString(`<authentication xmlns="google:remoting" method="spake2_curve25519">`)
	b.WriteString(`<certificate>` + certB64 + `</certificate>`)
	b.WriteString(`<spake-message>` + spakeMsgB64 + `</spake-message>`)
	if vhashB64 != "" {
		b.WriteString(`<verification-hash>` + vhashB64 + `</verification-hash>`)
	}
	b.WriteString(`</authentication></description>`)
	// transport/session-description only when we actually carry an SDP —
	// an empty <session-description> parses as sdp="" on the client and
	// breaks setRemoteDescription ("Expect line: v=").
	if answerSDP != "" {
		b.WriteString(`<transport xmlns="google:remoting:webrtc">`)
		b.WriteString(`<session-description type="answer">` + xmlEscape(normalizeSDPNewlines(answerSDP)) + `</session-description>`)
		b.WriteString(`</transport>`)
	}
	b.WriteString(`</content></jingle></cli:iq>`)
	return b.String()
}

// buildSessionInfoAuth: host's outgoing session-info (type=set). Per the
// WebClient jingle-builder.js:227-248 and Chromium jingle_session.cc, the
// authentication element hangs DIRECTLY under <jingle> (no <content>
// wrapper — a wrapped set is answered feature-not-implemented by the
// closed-source client).
func buildSessionInfoAuth(hostJID, clientJID, sid, spakeMsgB64, vhashB64 string) string {
	var b strings.Builder
	b.WriteString(`<iq xmlns="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="set" id="qd-auth-` + newReqID() + `">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="session-info" sid="` + xmlEscape(sid) + `">`)
	b.WriteString(`<authentication xmlns="google:remoting" method="spake2_curve25519">`)
	if spakeMsgB64 != "" {
		b.WriteString(`<spake-message>` + spakeMsgB64 + `</spake-message>`)
	}
	if vhashB64 != "" {
		b.WriteString(`<verification-hash>` + vhashB64 + `</verification-hash>`)
	}
	b.WriteString(`</authentication>`)
	b.WriteString(`</jingle></iq>`)
	return b.String()
}

// buildSessionInfoResult: reply to the client's session-info iq with
// type="result" carrying the host's authentication block. The Chromium
// closed-source client expects the host's SPAKE2 message + verification
// hash as the RESULT of its own session-info request (jingle_session.cc
// OnMessageResponse), not as a separate type="set" iq — a separate set is
// answered feature-not-implemented and the client then times out.
func buildSessionInfoResult(hostJID, clientJID, iqID, spakeMsgB64, vhashB64 string) string {
	var b strings.Builder
	b.WriteString(`<iq xmlns="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="result" id="` + xmlEscape(iqID) + `">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="session-info">`)
	b.WriteString(`<authentication xmlns="google:remoting" method="spake2_curve25519">`)
	if spakeMsgB64 != "" {
		b.WriteString(`<spake-message>` + spakeMsgB64 + `</spake-message>`)
	}
	if vhashB64 != "" {
		b.WriteString(`<verification-hash>` + vhashB64 + `</verification-hash>`)
	}
	b.WriteString(`</authentication>`)
	b.WriteString(`</jingle></iq>`)
	return b.String()
}

// buildTransportInfo wraps ICE candidates. jingle-builder.js:141-179.
func buildTransportInfo(hostJID, clientJID, sid string, cands []ICECandidateWire) string {
	var b strings.Builder
	b.WriteString(`<iq xmlns="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="set" id="qd-ti-` + newReqID() + `">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="transport-info" sid="` + xmlEscape(sid) + `">`)
	b.WriteString(`<content name="chromoting" creator="initiator">`)
	b.WriteString(`<transport xmlns="google:remoting:webrtc">`)
	for _, c := range cands {
		b.WriteString(`<candidate sdpMid="` + xmlEscape(c.Mid) + `" sdpMLineIndex="` + xmlEscape(c.MidIdx) + `">` + xmlEscape(c.CandSDP) + `</candidate>`)
	}
	b.WriteString(`</transport></content></jingle></iq>`)
	return b.String()
}

// buildTransportInfoSdpType sends an SDP inside transport-info, per the
// Chromium flow (webrtc_transport.cc carries offer/answer in
// transport-info; the closed-source client's session-initiate carries an
// empty <web:transport/> expecting exactly this).
func buildTransportInfoSdpType(hostJID, clientJID, sid, sdp, sdpType string) string {
	var b strings.Builder
	b.WriteString(`<iq xmlns="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="set" id="qd-tisdp-` + newReqID() + `">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="transport-info" sid="` + xmlEscape(sid) + `">`)
	b.WriteString(`<content name="chromoting" creator="initiator">`)
	b.WriteString(`<transport xmlns="google:remoting:webrtc">`)
	b.WriteString(`<session-description type="` + sdpType + `" signature="">` + xmlEscape(normalizeSDPNewlines(sdp)) + `</session-description>`)
	b.WriteString(`</transport></content></jingle></iq>`)
	return b.String()
}

// buildTransportInfoSdp sends an SDP (answer) inside transport-info, per the
// Chromium flow the WebClient implements in session.js:600-629.
func buildTransportInfoSdp(hostJID, clientJID, sid, sdp string) string {
	return buildTransportInfoSdpType(hostJID, clientJID, sid, sdp, "answer")
}

// buildSessionTerminate: <reason><success/></reason> per jingle-builder.js:256-277.
func buildSessionTerminate(hostJID, clientJID, sid string) string {
	return fmt.Sprintf(`<iq xmlns="jabber:client" to="%s" from="%s" type="set" id="qd-term-1">`+
		`<jingle xmlns="urn:xmpp:jingle:1" action="session-terminate" sid="%s"><reason><success/></reason></jingle></iq>`,
		xmlEscape(clientJID), xmlEscape(hostJID), xmlEscape(sid))
}

func b64encode(b []byte) string { return base64.StdEncoding.EncodeToString(b) }
func b64decode(s string) ([]byte, error) {
	return base64.StdEncoding.DecodeString(strings.TrimSpace(s))
}

// buildSessionAcceptType: session-accept with auth block and an SDP of the
// given type ("offer" for the host-offer flow used by the closed-source
// Windows client, "answer" for the WebClient client-offer flow).
func buildSessionAcceptType(hostJID, clientJID, sid, spakeMsgB64, vhashB64, certB64, sdp, sdpType string) string {
	var b strings.Builder
	b.WriteString(`<iq xmlns="jabber:client" to="` + xmlEscape(clientJID) + `" from="` + xmlEscape(hostJID) + `" type="set" id="qd-accept-1">`)
	b.WriteString(`<jingle xmlns="urn:xmpp:jingle:1" action="session-accept" sid="` + xmlEscape(sid) + `" responder="` + xmlEscape(hostJID) + `">`)
	// Captured verbatim from the official Windows host's session-accept
	// (signal_debug log): NO channel-config block in the description — the
	// client keeps the config from its own session-initiate; adding one
	// triggers InitializeConfigFromDescription (errors 27/3).
	b.WriteString(`<rem:attachments xmlns:rem="google:remoting"><rem:host-attributes>ChromiumBrand,OfficialBuild</rem:host-attributes></rem:attachments>`)
	b.WriteString(`<content name="chromoting" creator="initiator">`)
	b.WriteString(`<description xmlns="google:remoting">`)
	b.WriteString(`<authentication method="spake2_curve25519">`)
	b.WriteString(`<certificate>` + certB64 + `</certificate>`)
	b.WriteString(`<spake-message>` + spakeMsgB64 + `</spake-message>`)
	if vhashB64 != "" {
		b.WriteString(`<verification-hash>` + vhashB64 + `</verification-hash>`)
	}
	b.WriteString(`</authentication></description>`)
	// Empty transport exactly as the official host sends; the SDP travels
	// via a separate transport-info.
	b.WriteString(`<web:transport xmlns:web="google:remoting:webrtc"/>`)
	b.WriteString(`</content></jingle></iq>`)
	return b.String()
}
