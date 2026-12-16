package service

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

var ErrPresenceUnavailable = errors.New("device presence unavailable")
var ErrDeviceListChanged = errors.New("device list changed before cursor")

type AdminDeviceAnchor struct {
	Online bool
	Prefix string
}

type AdminDevicePage struct {
	Devices []models.Device
	States  map[string]PresenceState
	Total   int64
	Next    *AdminDeviceAnchor
}

// ListAdmin only needs to read all matching keys when Redis participates
// in ordering or filtering. The exact states that chose the page are also
// used for the response, even when a device disconnects while users load.
func (s *DeviceService) ListAdmin(ctx context.Context, p DeviceAdminListParams, online *bool, presence *PresenceService, prior *AdminDeviceAnchor) (AdminDevicePage, error) {
	var page AdminDevicePage
	var keys []repository.AdminDeviceKey
	var ids []string
	var err error
	usePresence := p.Sort == "online" || online != nil
	if !usePresence && prior != nil {
		return AdminDevicePage{}, ErrDeviceListChanged
	}
	if usePresence {
		keys, err = s.repo.AdminKeys(ctx, p)
		ids = make([]string, len(keys))
		for i := range keys {
			ids[i] = keys[i].DeviceID
		}
	} else {
		page.Devices, page.Total, err = s.repo.ListAdmin(ctx, p)
		ids = make([]string, len(page.Devices))
		for i := range page.Devices {
			ids[i] = page.Devices[i].DeviceID
		}
	}
	if err != nil {
		return AdminDevicePage{}, err
	}
	page.States, err = presence.ReadStates(ctx, ids)
	if err != nil {
		return AdminDevicePage{}, fmt.Errorf("%w: %w", ErrPresenceUnavailable, err)
	}
	if usePresence {
		var selected []uint
		selected, err = page.selectPresenceKeys(keys, p, online, prior)
		if err != nil {
			return AdminDevicePage{}, err
		}
		page.Devices, err = s.repo.AdminPageByID(ctx, selected)
		if err == nil && len(page.Devices) != len(selected) {
			return AdminDevicePage{}, ErrDeviceListChanged
		}
	}
	return page, err
}

// Walk each status group in stable SQL order. Two linear passes avoid a
// comparison sort. Hash only the already visited prefix through its anchor.
// Changes inside the unread suffix are safe, including presence transitions
// that do not move any device across the boundary. The hash is a consistency
// check, not an authorization mechanism.
func (page *AdminDevicePage) selectPresenceKeys(keys []repository.AdminDeviceKey, p DeviceAdminListParams, filter *bool, prior *AdminDeviceAnchor) ([]uint, error) {
	ids := make([]uint, 0, p.Limit)
	digest := sha256.New()
	prefix := func() string { return base64.RawURLEncoding.EncodeToString(digest.Sum(nil)) }
	var identity [9]byte
	after := p.AfterID == 0
	passes := 1
	if p.Sort == "online" {
		passes = 2
	}
	for pass := range passes {
		wantOnline := (p.Order != "asc") == (pass == 0)
		for _, key := range keys {
			online := page.States[key.DeviceID].Online
			if (passes == 2 && wantOnline != online) || (filter != nil && online != *filter) {
				continue
			}
			page.Total++
			// Limit includes the single lookahead row used by the HTTP handler.
			if len(ids) < p.Limit-1 {
				binary.BigEndian.PutUint64(identity[:8], uint64(key.ID))
				identity[8] = 0
				if online {
					identity[8] = 1
				}
				digest.Write(identity[:])
			}
			if !after {
				after = key.ID == p.AfterID
				if after && prior != nil && (prior.Online != online || prior.Prefix != prefix()) {
					return nil, ErrDeviceListChanged
				}
				continue
			}
			if len(ids) < p.Limit {
				ids = append(ids, key.ID)
				if len(ids) == p.Limit-1 {
					page.Next = &AdminDeviceAnchor{Online: online, Prefix: prefix()}
				}
			}
		}
	}
	if !after || (p.AfterID != 0 && len(ids) == 0) {
		return nil, ErrDeviceListChanged
	}
	return ids, nil
}
