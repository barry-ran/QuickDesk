package main

// com.canonical.dbusmenu implementation for the tray menu.

import (
	"fmt"

	"github.com/godbus/dbus/v5"
)

// Menu item ids (stable, matches the layout below).
const (
	menuIDAbout    = 1
	menuIDDevice   = 2
	menuIDCode     = 3
	menuIDCopyCode = 4
	menuIDCopyID   = 5
	menuIDQuit     = 6
)

// dbusMenu implements com.canonical.dbusmenu over our fixed item tree:
//
//	1 设备ID: <id>      (disabled, info line)
//	2 访问码: <code>    (disabled, info line)
//	3 状态: <state>     (disabled, info line)
//	--- separator
//	4 复制访问码
//	5 复制设备ID
//	--- separator
//	6 退出
type dbusMenu struct {
	t *tray
}

// layoutEntry is one node in the GetLayout tree.
type layoutEntry struct {
	id        uint32
	label     string
	enabled   bool
	separator bool
}

func (t *tray) layout() []layoutEntry {
	st := t.Status()
	stateText := "离线"
	if st.Online {
		stateText = "在线"
	}
	return []layoutEntry{
		{menuIDAbout, "QuickDesk 被控端", false, false},
		{0, "", false, true},
		{menuIDDevice, fmt.Sprintf("设备ID: %s", st.DeviceID), false, false},
		{menuIDCode, fmt.Sprintf("访问码: %s", st.AccessCode), false, false},
		{menuIDCode + 100, fmt.Sprintf("状态: %s", stateText), false, false},
		{0, "", false, true},
		{menuIDCopyCode, "复制访问码", st.AccessCode != "", false},
		{menuIDCopyID, "复制设备ID", st.DeviceID != "", false},
		{0, "", false, true},
		{menuIDQuit, "退出被控服务", true, false},
	}
}

// GetLayout (u parent, i recursionDepth) → (u revision, (ia{sv}av))
func (m *dbusMenu) GetLayout(parentID uint32, depth int32, propertyNames []string) (uint32, dbus.Variant, *dbus.Error) {
	items := m.t.layout()
	rev := m.t.menuRevLocked()

	// Build nested variant tree: (id, props, children)
	children := make([]dbus.Variant, 0, len(items))
	for _, it := range items {
		props := map[string]dbus.Variant{
			"type":     dbus.MakeVariant("standard"),
			"enabled":  dbus.MakeVariant(it.enabled),
			"visible":  dbus.MakeVariant(true),
		}
		if it.separator {
			props["type"] = dbus.MakeVariant("separator")
		} else {
			props["label"] = dbus.MakeVariant(it.label)
		}
		children = append(children, dbus.MakeVariant(
			struct {
				ID       uint32
				Props    map[string]dbus.Variant
				Children []dbus.Variant
			}{it.id, props, nil}))
	}

	layout := dbus.MakeVariant(struct {
		ID       uint32
		Props    map[string]dbus.Variant
		Children []dbus.Variant
	}{
		ID:    parentID,
		Props: map[string]dbus.Variant{"children-display": dbus.MakeVariant("submenu")},
		Children: children,
	})
	return rev, layout, nil
}

func (t *tray) menuRevLocked() uint32 {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.menuRev
}

// GetGroupProperties → (ia{sv} items, a(uu) errors)
func (m *dbusMenu) GetGroupProperties(ids []uint32, propertyNames []string) ([]struct {
	ID    uint32
	Props map[string]dbus.Variant
}, []struct {
	P0 uint32
	P1 uint32
}, *dbus.Error) {
	items := m.t.layout()
	byID := map[uint32]layoutEntry{}
	for _, it := range items {
		byID[it.id] = it
	}
	var out []struct {
		ID    uint32
		Props map[string]dbus.Variant
	}
	for _, id := range ids {
		it, ok := byID[id]
		if !ok {
			continue
		}
		props := map[string]dbus.Variant{
			"type":    dbus.MakeVariant("standard"),
			"enabled": dbus.MakeVariant(it.enabled),
			"visible": dbus.MakeVariant(true),
		}
		if it.separator {
			props["type"] = dbus.MakeVariant("separator")
		} else {
			props["label"] = dbus.MakeVariant(it.label)
		}
		out = append(out, struct {
			ID    uint32
			Props map[string]dbus.Variant
		}{id, props})
	}
	return out, nil, nil
}

// GetProperty → v
func (m *dbusMenu) GetProperty(id uint32, name string) (dbus.Variant, *dbus.Error) {
	items, _, err := m.GetGroupProperties([]uint32{id}, nil)
	if err != nil || len(items) == 0 {
		return dbus.Variant{}, dbus.NewError("com.canonical.dbusmenu.Error.UnknownProperty", []interface{}{})
	}
	v, ok := items[0].Props[name]
	if !ok {
		return dbus.Variant{}, dbus.NewError("com.canonical.dbusmenu.Error.UnknownProperty", []interface{}{})
	}
	return v, nil
}

// Event: menu item activation.
func (m *dbusMenu) Event(id uint32, eventID string, data dbus.Variant, timestamp uint32) *dbus.Error {
	if eventID != "clicked" {
		return nil
	}
	t := m.t
	switch id {
	case menuIDCopyCode:
		if t.onCopyCode != nil {
			t.onCopyCode()
		}
	case menuIDCopyID:
		if t.onCopyID != nil {
			t.onCopyID()
		}
	case menuIDQuit:
		if t.onQuit != nil {
			t.onQuit()
		}
	}
	return nil
}

// AboutToShow → b (false = nothing changed, no update needed)
func (m *dbusMenu) AboutToShow(parentID uint32) (bool, *dbus.Error) { return false, nil }

// Start/Stop are no-ops (dbusmenu serves over the exported connection).
func (m *dbusMenu) Start() {}
func (m *dbusMenu) Stop()  {}
