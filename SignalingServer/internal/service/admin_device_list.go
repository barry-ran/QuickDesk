package service

import (
	"context"
	"errors"
	"fmt"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

var ErrPresenceUnavailable = errors.New("device presence unavailable")

type AdminDevicePage struct {
	Devices []models.Device
	States  map[string]PresenceState
	Total   int64
}

// ListAdmin only needs to read all matching keys when Redis participates
// in ordering or filtering. The exact states that chose the page are also
// used for the response, even when a device disconnects while users load.
func (s *DeviceService) ListAdmin(ctx context.Context, p DeviceAdminListParams, online *bool, presence *PresenceService) (AdminDevicePage, error) {
	var page AdminDevicePage
	var keys []repository.AdminDeviceKey
	var ids []string
	var err error
	usePresence := p.Sort == "online" || online != nil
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
		selected, page.Total = adminPresencePage(keys, page.States, p, online)
		page.Devices, err = s.repo.AdminPageByID(ctx, selected)
	}
	return page, err
}

// Walk each status group in stable SQL order. Two linear passes avoid a
// comparison sort and only retain page-sized ID storage. The prior cursor
// remains an opaque ID in V1, including when a page crosses groups.
func adminPresencePage(keys []repository.AdminDeviceKey, states map[string]PresenceState, p DeviceAdminListParams, filter *bool) ([]uint, int64) {
	ids := make([]uint, 0, p.Limit)
	var total int64
	after := p.AfterID == 0
	passes := 1
	if p.Sort == "online" {
		passes = 2
	}
	for pass := range passes {
		wantOnline := (p.Order != "asc") == (pass == 0)
		for _, key := range keys {
			online := states[key.DeviceID].Online
			if (passes == 2 && wantOnline != online) || (filter != nil && online != *filter) {
				continue
			}
			total++
			if !after {
				after = key.ID == p.AfterID
				continue
			}
			if len(ids) < p.Limit {
				ids = append(ids, key.ID)
			}
		}
	}
	return ids, total
}
