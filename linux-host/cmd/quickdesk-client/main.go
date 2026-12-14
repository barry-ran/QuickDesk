// quickdesk-client: QuickDesk controlled-side client for Ubuntu with a
// system-tray UI. Embeds pkg/host; the tray is a pure-Go implementation of
// the StatusNotifierItem (org.kde) + com.canonical.dbusmenu protocols via
// godbus — no CGO, cross-compilable from Windows.
package main

import (
	"log"
	"os"
	"path/filepath"
	"sync"

	"quickdesk-linux-host/pkg/host"
)

func main() {
	log.SetFlags(log.LstdFlags)

	home, err := os.UserHomeDir()
	if err != nil {
		log.Fatalf("home dir: %v", err)
	}
	statePath := filepath.Join(home, ".local", "share", "quickdesk", "host-state.json")

	h := host.New(host.Options{
		ServerURL: envOr("QD_SERVER_URL", "ws://localhost:8000"),
		APIKey:    envOr("QD_API_KEY", ""),
		StatePath: statePath,
	})

	tray := newTray()
	tray.onCopyCode = func() {
		if st := loadStatus(); st.AccessCode != "" {
			setClipboard(st.AccessCode)
		}
	}
	tray.onCopyID = func() {
		if st := loadStatus(); st.DeviceID != "" {
			setClipboard(st.DeviceID)
		}
	}
	tray.onQuit = func() {
		h.Stop()
		os.Exit(0)
	}
	tray.Start() // non-blocking DBus loop

	h.OnStatus(func(st host.Status) {
		log.Printf("[status] device=%s code=%s online=%v session=%v",
			st.DeviceID, st.AccessCode, st.Online, st.Session)
		saveStatus(st)
		tray.Update(st)
	})

	if err := h.Start(); err != nil {
		log.Fatalf("host start: %v", err)
	}

	host.WaitSignal()
	h.Stop()
}

var (
	mu     sync.Mutex
	status host.Status
)

func saveStatus(st host.Status) { mu.Lock(); status = st; mu.Unlock() }
func loadStatus() host.Status   { mu.Lock(); defer mu.Unlock(); return status }

// envOr returns the environment variable value or the given default.
func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
