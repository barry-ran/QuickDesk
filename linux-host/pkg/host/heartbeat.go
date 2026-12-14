package host

import (
	"log"
	"sync"
	"time"
)

// HeartbeatKeeper posts /heartbeat at the server-suggested interval so the
// device shows online (presence is WS + heartbeat TTL dual-channel).
type HeartbeatKeeper struct {
	api  *APIClient
	id   string
	sec  string
	stop chan struct{}
	done sync.WaitGroup
}

func StartHeartbeat(api *APIClient, s *HostState) *HeartbeatKeeper {
	h := &HeartbeatKeeper{api: api, id: s.DeviceID, sec: s.DeviceSecret, stop: make(chan struct{})}
	h.done.Add(1)
	go h.loop()
	return h
}

func (h *HeartbeatKeeper) loop() {
	defer h.done.Done()
	interval := 30 * time.Second
	for {
		resp, err := h.api.Heartbeat(h.id, h.sec)
		if err != nil {
			log.Printf("[heartbeat] %v", err)
		} else if resp.SuggestedHeartbeatInterval > 0 {
			interval = time.Duration(resp.SuggestedHeartbeatInterval) * time.Second
		}
		select {
		case <-time.After(interval):
		case <-h.stop:
			return
		}
	}
}

func (h *HeartbeatKeeper) Stop() {
	close(h.stop)
	h.done.Wait()
}
