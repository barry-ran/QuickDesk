package service

import (
	"sync"
	"time"
)

type MetricsService struct {
	http httpMetrics

	mu            sync.RWMutex
	signalHosts   map[string]struct{}
	signalClients map[string]map[string]struct{}
	eventUsers    map[uint]int
}

type MetricsSnapshot struct {
	APIWindow            APIWindow `json:"api_window"`
	APIRequestsToday     int64     `json:"api_requests_today"`
	WebSocketConnections int       `json:"websocket_connections"`
	SignalHosts          int       `json:"signal_hosts"`
	SignalClients        int       `json:"signal_clients"`
	EventStreams         int       `json:"event_streams"`
}

func NewMetricsService() *MetricsService {
	return newMetricsService(time.Now)
}

func newMetricsService(now func() time.Time) *MetricsService {
	return &MetricsService{
		http: httpMetrics{
			now:     now,
			started: now().Unix(),
			routes:  make(map[apiRoute]*apiSeries),
		},
		signalHosts:   map[string]struct{}{},
		signalClients: map[string]map[string]struct{}{},
		eventUsers:    map[uint]int{},
	}
}

func (m *MetricsService) MarkSignalConnected(role SignalRole, deviceID, clientID string) {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	switch role {
	case SignalRoleHost:
		m.signalHosts[deviceID] = struct{}{}
	case SignalRoleClient:
		clients := m.signalClients[deviceID]
		if clients == nil {
			clients = map[string]struct{}{}
			m.signalClients[deviceID] = clients
		}
		clients[clientID] = struct{}{}
	}
}

func (m *MetricsService) MarkSignalDisconnected(role SignalRole, deviceID, clientID string) {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	switch role {
	case SignalRoleHost:
		delete(m.signalHosts, deviceID)
	case SignalRoleClient:
		if clients := m.signalClients[deviceID]; clients != nil {
			delete(clients, clientID)
			if len(clients) == 0 {
				delete(m.signalClients, deviceID)
			}
		}
	}
}

func (m *MetricsService) MarkEventConnected(userID uint) {
	if m == nil {
		return
	}
	m.mu.Lock()
	m.eventUsers[userID]++
	m.mu.Unlock()
}

func (m *MetricsService) MarkEventDisconnected(userID uint) {
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if n := m.eventUsers[userID]; n <= 1 {
		delete(m.eventUsers, userID)
	} else {
		m.eventUsers[userID] = n - 1
	}
}

func (m *MetricsService) Snapshot() MetricsSnapshot {
	if m == nil {
		return MetricsSnapshot{}
	}
	today, window := m.http.snapshot()
	m.mu.RLock()
	defer m.mu.RUnlock()

	signalClients := 0
	for _, clients := range m.signalClients {
		signalClients += len(clients)
	}
	eventStreams := 0
	for _, n := range m.eventUsers {
		eventStreams += n
	}

	return MetricsSnapshot{
		APIRequestsToday:     today,
		APIWindow:            window,
		WebSocketConnections: len(m.signalHosts) + signalClients + eventStreams,
		SignalHosts:          len(m.signalHosts),
		SignalClients:        signalClients,
		EventStreams:         eventStreams,
	}
}

func dayKey(t time.Time) int64 {
	y, month, day := t.Date()
	return int64(y*10000 + int(month)*100 + day)
}
