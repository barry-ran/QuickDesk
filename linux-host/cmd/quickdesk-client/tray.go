package main

// Pure-Go system tray for Ubuntu via godbus:
//   - org.kde.StatusNotifierItem (SNI): the icon registered on the session bus
//   - com.canonical.dbusmenu: the right-click menu (About/Copy/Quit)
// Ubuntu Desktop ships the AppIndicator extension, so an SNI registered on
// the session bus shows up in the top-right tray area.

import (
	"fmt"
	"log"
	"os"
	"sync"

	"quickdesk-linux-host/pkg/host"

	"github.com/godbus/dbus/v5"
	"github.com/godbus/dbus/v5/introspect"
	"github.com/godbus/dbus/v5/prop"
)

const (
	sniInterface = "org.kde.StatusNotifierItem"
	menuIface    = "com.canonical.dbusmenu"
	busNameTpl   = "org.quickdesk.client_%d"
	objPath      = "/org/quickdesk/client"
)

type tray struct {
	mu       sync.Mutex
	conn     *dbus.Conn
	status   host.Status
	menuID   uint32 // next menu item id
	onCopyID   func()
	onCopyCode func()
	onQuit     func()

	// dbusmenu revision — bump on every layout change so the shell reloads
	menuRev uint32
}

func newTray() *tray { return &tray{menuID: 1} }

func (t *tray) Status() host.Status {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.status
}

// Update refreshes the tooltip/label texts shown by the tray.
func (t *tray) Update(st host.Status) {
	t.mu.Lock()
	t.status = st
	t.mu.Unlock()

	stateText := "离线"
	if st.Online {
		stateText = "在线"
	}
	if t.conn != nil {
		props := map[string]dbus.Variant{
			"Title":   dbus.MakeVariant(fmt.Sprintf("QuickDesk — %s", stateText)),
			"ToolTip": dbus.MakeVariant(map[string]dbus.Variant{
				"icon-name": dbus.MakeVariant("quickdesk"),
				"title":     dbus.MakeVariant("QuickDesk 被控端"),
				"text": dbus.MakeVariant(fmt.Sprintf("设备ID %s\n访问码 %s\n状态 %s",
					st.DeviceID, st.AccessCode, stateText)),
			}),
		}
		p, err := prop.Export(t.conn, objPath, map[string]map[string]*prop.Prop{
			sniInterface: propsToProp(props),
		})
		_ = p
		if err == nil {
			_ = p
		}
		// Simplest reliable refresh: re-emit NewToolTip signal
		_ = t.conn.Emit(objPath, sniInterface+".NewToolTip")
	}
}

// Start registers the StatusNotifierItem and the dbusmenu tree on the
// session bus, then serves requests until the process exits.
func (t *tray) Start() {
	go t.run()
}

func (t *tray) run() {
	conn, err := dbus.SessionBus()
	if err != nil {
		log.Printf("[tray] session bus unavailable: %v (no tray UI; headless mode)", err)
		return
	}
	t.mu.Lock()
	t.conn = conn
	t.mu.Unlock()

	name := fmt.Sprintf(busNameTpl, os.Getpid())
	if _, err := conn.RequestName(name, dbus.NameFlagDoNotQueue); err != nil {
		log.Printf("[tray] request name: %v", err)
		return
	}

	// Export SNI properties
	propsSpec := map[string]map[string]*prop.Prop{
		sniInterface: {
			"Category":            &prop.Prop{Value: "SystemStatus"},
			"Id":                  &prop.Prop{Value: "quickdesk-client"},
			"Title":               &prop.Prop{Value: "QuickDesk 被控端"},
			"Status":              &prop.Prop{Value: "Active"},
			"IconName":            &prop.Prop{Value: "computer"},
			"ToolTip":             &prop.Prop{Value: map[string]dbus.Variant{"title": dbus.MakeVariant("QuickDesk 被控端"), "text": dbus.MakeVariant("启动中…")}},
			"Menu":                &prop.Prop{Value: dbus.ObjectPath(objPath)},
			"ItemIsMenu":          &prop.Prop{Value: false},
		},
	}
	props, err := prop.Export(conn, objPath, propsSpec)
	if err != nil {
		log.Printf("[tray] prop export: %v", err)
		return
	}

	// Export dbusmenu
	menu := &dbusMenu{t: t}
	if err := conn.Export(menu, dbus.ObjectPath(objPath), menuIface); err != nil {
		log.Printf("[tray] menu export: %v", err)
		return
	}
	if err := conn.Export(introspect.NewIntrospectable(t.nodeXML()), dbus.ObjectPath(objPath), "org.freedesktop.DBus.Introspectable"); err != nil {
		log.Printf("[tray] introspect export: %v", err)
		return
	}
	_ = props

	// Announce to the shell (StatusNotifierWatcher). The SNI registration
	// signature is (s) — a plain string object path, not an object path
	// variant (passing dbus.ObjectPath produced type mismatch "(o)" vs "(s)").
	watcher := conn.Object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
	if err := watcher.Call("org.kde.StatusNotifierWatcher.RegisterStatusNotifierItem", 0, objPath).Err; err != nil {
		log.Printf("[tray] register with watcher failed: %v (no AppIndicator shell?)", err)
	} else {
		log.Printf("[tray] registered %s", name)
	}

	// Serve forever
	select {}
}

func propsToProp(m map[string]dbus.Variant) map[string]*prop.Prop {
	out := make(map[string]*prop.Prop, len(m))
	for k, v := range m {
		out[k] = &prop.Prop{Value: v.Value()}
	}
	return out
}


// nodeXML returns the introspection XML describing the exported interfaces.
func (t *tray) nodeXML() *introspect.Node {
	return &introspect.Node{
		Interfaces: []introspect.Interface{
			{Name: sniInterface},
			{Name: menuIface},
		},
	}
}
