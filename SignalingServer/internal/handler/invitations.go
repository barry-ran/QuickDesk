package handler

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/service"
)

func invitationFailure(c *gin.Context, err error) {
	switch {
	case errors.Is(err, service.ErrDeviceNotOwned), errors.Is(err, gorm.ErrRecordNotFound):
		ProblemForbidden(c, ProblemCodeForbidden, "Device ownership required")
	case errors.Is(err, service.ErrInvalidInvitation):
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid invitation")
	default:
		ProblemInternal(c, "Invitation service unavailable")
	}
}

func (h *RealtimeHandler) CreateInvitation(c *gin.Context) {
	var options service.InvitationOptions
	if err := c.ShouldBindJSON(&options); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "Invalid role, expiry or use limit")
		return
	}
	result, err := h.invitations.Create(c.Request.Context(), c.Param("device_id"), middleware.MustUserID(c), options)
	if err != nil {
		invitationFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusCreated, result)
}

func (h *RealtimeHandler) ListInvitations(c *gin.Context) {
	items, err := h.invitations.List(c.Request.Context(), c.Param("device_id"), middleware.MustUserID(c))
	if err != nil {
		invitationFailure(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (h *RealtimeHandler) RevokeInvitation(c *gin.Context) {
	err := h.invitations.Revoke(c.Request.Context(), c.Param("device_id"), middleware.MustUserID(c), c.Param("invitation_id"))
	if err != nil {
		invitationFailure(c, err)
		return
	}
	c.Status(http.StatusNoContent)
}

var invitationClient = regexp.MustCompile(`^qdi_[a-zA-Z0-9_-]{1,124}$`)

func (h *RealtimeHandler) invitationHost(device string) *signalConn {
	h.signalMu.RLock()
	defer h.signalMu.RUnlock()
	host := h.signalHosts[device]
	if host == nil || host.inviteContext == "" {
		return nil
	}
	return host
}

// Parse Jingle as XML. A payload string or an unrelated nested element
// containing the words "session-initiate" never constitutes a grant request.
func jingleAction(payload string) (string, string, bool) {
	parser := xml.NewDecoder(strings.NewReader(payload))
	var action, sid string
	depth := 0
	root, seen, result := false, false, false
	for {
		token, err := parser.Token()
		if err == io.EOF {
			return action, sid, root && depth == 0
		}
		if err != nil {
			return "", "", false
		}
		switch item := token.(type) {
		case xml.StartElement:
			depth++
			if depth == 1 {
				if root || item.Name.Local != "iq" {
					return "", "", false
				}
				root = true
				var iqType, id string
				for _, attr := range item.Attr {
					switch attr.Name.Local {
					case "type":
						if attr.Name.Space != "" || iqType != "" || attr.Value == "" {
							return "", "", false
						}
						iqType = attr.Value
					case "id":
						if attr.Name.Space != "" || id != "" || strings.TrimSpace(attr.Value) == "" {
							return "", "", false
						}
						id = attr.Value
					}
				}
				result = iqType == "result"
				if result && (id == "" || (item.Name.Space != "" && item.Name.Space != "jabber:client")) {
					return "", "", false
				}
				continue
			}
			if item.Name.Local != "jingle" {
				if result {
					return "", "", false
				}
				continue
			}
			if seen || depth != 2 || (item.Name.Space != "" && item.Name.Space != "urn:xmpp:jingle:1") {
				return "", "", false
			}
			seen = true
			// Qt, Web and Android acknowledge an IQ by its id with an empty
			// Jingle element. Leave action and sid empty so this cannot start a session.
			if result {
				for _, attr := range item.Attr {
					if attr.Name.Space != "xmlns" && attr.Name != (xml.Name{Local: "xmlns"}) {
						return "", "", false
					}
				}
				continue
			}
			for _, attr := range item.Attr {
				switch attr.Name.Local {
				case "action":
					if action != "" || attr.Value == "" || attr.Name.Space != "" {
						return "", "", false
					}
					action = attr.Value
				case "sid":
					if sid != "" || attr.Value == "" || attr.Name.Space != "" {
						return "", "", false
					}
					sid = attr.Value
				}
			}
			if action == "" || sid == "" {
				return "", "", false
			}
		case xml.EndElement:
			depth--
		case xml.Directive:
			return "", "", false
		case xml.CharData:
			if (depth == 0 || result) && strings.TrimSpace(string(item)) != "" {
				return "", "", false
			}
		}
	}
}

// Rebuild the client envelope from the two documented fields. Client-supplied
// auth frames, invitation metadata and routing identities never transit.
func (h *RealtimeHandler) relayClient(from, host *signalConn, raw []byte) {
	var frame struct {
		Type    string `json:"type"`
		Payload string `json:"payload"`
	}
	if json.Unmarshal(raw, &frame) != nil || !strings.HasPrefix(strings.TrimSpace(frame.Payload), "<") || strings.EqualFold(frame.Type, "auth_ok") {
		return
	}
	outgoing := gin.H{"client_id": from.clientID, "payload": frame.Payload}
	if from.invitation != nil {
		if host != from.inviteHost || host.inviteContext == "" {
			return
		}
		action, sid, ok := jingleAction(frame.Payload)
		if !ok {
			return
		}
		if from.inviteSID == "" {
			if action != "session-initiate" {
				return
			}
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			grant := from.invitation
			var err error
			if grant.Access != nil {
				err = h.access.Check(ctx, from.deviceID, host.inviteContext, grant)
			} else {
				err = h.invitations.Consume(ctx, from.deviceID, *grant)
			}
			if err != nil {
				from.send(mustMarshal(gin.H{"type": "error", "code": "AUTH_INVALID"}))
				return
			}
			from.inviteSID = sid
			outgoing["qd_invite"] = gin.H{"context": host.inviteContext, "role": grant.Role, "verifier": grant.Verifier}
			grant.Verifier = ""
		} else if action == "session-initiate" || (sid != "" && sid != from.inviteSID) {
			return
		}
	}
	host.send(mustMarshal(outgoing))
}
