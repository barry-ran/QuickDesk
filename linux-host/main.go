// quickdesk-linux-host: QuickDesk controlled-side client for Linux.
// Thin CLI shell over pkg/host; the tray/GUI app uses the same library.
package main

import (
	"flag"
	"log"

	"quickdesk-linux-host/pkg/host"
)

func main() {
	serverURL := flag.String("server", "ws://localhost:8000", "signaling server base URL (ws:// or http://)")
	apiKey := flag.String("api-key", "", "signaling server API key")
	stateFile := flag.String("state", "/var/lib/quickdesk/host-state.json", "persistent device_id/device_secret state")
	accessCode := flag.String("access-code", "", "fixed access code (random if empty)")
	flag.Parse()

	h := host.New(host.Options{
		ServerURL:  *serverURL,
		APIKey:     *apiKey,
		StatePath:  *stateFile,
		AccessCode: *accessCode,
	})
	h.OnStatus(func(st host.Status) {
		log.Printf("[status] device=%s code=%s online=%v session=%v",
			st.DeviceID, st.AccessCode, st.Online, st.Session)
	})
	if err := h.Start(); err != nil {
		log.Fatalf("start: %v", err)
	}
	host.WaitSignal()
	h.Stop()
}
