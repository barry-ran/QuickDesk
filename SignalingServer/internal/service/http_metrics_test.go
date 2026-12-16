package service

import (
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestAPIWindowCutoffsAndLatency(t *testing.T) {
	start := time.Date(2026, 1, 2, 23, 56, 0, 0, time.UTC)
	now := start
	m := newMetricsService(func() time.Time { return now })
	record := func(offset int, code int, duration time.Duration) {
		now = start.Add(time.Duration(offset) * time.Second)
		m.RecordHTTPResult("/v1/devices/123456789/heartbeat", "POST", "/v1/devices/:device_id/heartbeat", code, duration)
	}
	record(0, 500, 10*time.Second) // evicted when t reaches 300
	record(1, 404, 500*time.Microsecond)
	record(270, 502, time.Second)
	record(271, 200, 999*time.Millisecond)
	record(300, 201, 2*time.Second)
	snap := m.Snapshot()
	w := snap.APIWindow
	if snap.APIRequestsToday != 3 || w.WindowSeconds != 300 || w.ObservedSeconds != 300 || w.SlowThresholdMS != 1000 {
		t.Fatalf("daily reset or duration incorrect: %+v", snap)
	}
	if w.Requests != 4 || w.Failed != 2 || w.ServerErrors != 1 || w.ClientErrors != 1 ||
		w.ServerErrorRate != 25 || w.SlowRequests != 2 || w.RPS != 4.0/300 ||
		w.MaxMS != 2000 || w.AverageMS != 999.875 {
		t.Fatalf("unexpected counters: %+v", w)
	}
	if w.Trend[0].Requests != 1 || w.Trend[8] != (APITrend{Requests: 1, ServerErrors: 1}) || w.Trend[9].Requests != 2 {
		t.Fatalf("trend is not aligned to query time: %+v", w.Trend)
	}
	if len(w.Endpoints) != 1 || w.Endpoints[0].APIStats != w.APIStats {
		t.Fatalf("unexpected endpoints: %+v", w.Endpoints)
	}
	now = now.Add(5 * time.Minute)
	w = m.Snapshot().APIWindow
	if w.APIStats != (APIStats{}) || w.RPS != 0 || len(w.Endpoints) != 0 || w.Trend != ([10]APITrend{}) {
		t.Fatalf("stale data in idle snapshot: %+v", w)
	}
	raw, err := json.Marshal(w)
	if err != nil || !strings.Contains(string(raw), `"endpoints":[]`) {
		t.Fatalf("invalid idle contract: %s (%v)", raw, err)
	}
}

func TestAPIWindowWarmupAndExclusions(t *testing.T) {
	now := time.Date(2026, 1, 2, 12, 0, 0, 0, time.UTC)
	m := newMetricsService(func() time.Time { return now })
	m.RecordHTTPRequest("/v1/legacy")
	for _, route := range []string{"/health", "/v1/admin", "/v1/realtime", "/v1/realtime/events", "/v1/admin/connections"} {
		m.RecordHTTPResult(route, "GET", route, 500, time.Hour)
	}
	m.RecordHTTPResult("/v1/me", "OPTIONS", "/v1/me", 400, time.Second)
	m.RecordHTTPResult("/v1/missing", "GET", "", 404, time.Hour)
	m.RecordHTTPResult("/v1/me", "PUT", "/v1/me", 200, 2*time.Millisecond)
	m.RecordHTTPResult("/v1/me", "GET", "/v1/me", 200, time.Millisecond)
	m.RecordHTTPResult("/v1/me", "GET", "/v1/me", 401, 3*time.Millisecond)
	snapshot := m.Snapshot()
	w := snapshot.APIWindow
	if snapshot.APIRequestsToday != 10 || w.Requests != 3 || w.AverageMS != 2 || w.MaxMS != 3 ||
		w.RPS != 3 || w.ObservedSeconds != 1 || w.Failed != 1 || w.ServerErrors != 0 || w.SlowRequests != 0 {
		t.Fatalf("incorrect warm-up or exclusions: %+v", snapshot)
	}
	if len(w.Endpoints) != 2 || w.Endpoints[0].Method != "GET" || w.Endpoints[0].Requests != 2 || w.Endpoints[1].Method != "PUT" {
		t.Fatalf("unexpected grouping/order: %+v", w.Endpoints)
	}
	now = now.Add(29 * time.Second)
	if w = m.Snapshot().APIWindow; w.ObservedSeconds != 30 || w.RPS != 0.1 || w.Trend[9].Requests != 3 {
		t.Fatalf("unexpected warm-up sample: %+v", w)
	}
	now = now.Add(24 * time.Hour)
	if m.Snapshot().APIRequestsToday != 0 {
		t.Fatal("stale UTC day")
	}
}

func TestAPIWindowConcurrentRollover(t *testing.T) {
	now := time.Date(2026, 3, 2, 7, 59, 59, 0, time.FixedZone("east", 8*3600))
	m := newMetricsService(func() time.Time { return now })
	m.RecordHTTPRequest("/v1/legacy")
	now = now.Add(time.Second)
	var wg sync.WaitGroup
	for range 12 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range 200 {
				m.RecordHTTPResult("/v1/me", "GET", "/v1/me", 500, 2*time.Second)
				if i%10 == 0 {
					w := m.Snapshot().APIWindow
					if w.Requests != w.Failed || w.Requests != w.SlowRequests || w.Requests != w.Trend[9].ServerErrors {
						t.Errorf("inconsistent snapshot: %+v", w)
						return
					}
				}
			}
		}()
	}
	wg.Wait()
	s := m.Snapshot()
	if s.APIRequestsToday != 2400 || s.APIWindow.Requests != 2400 {
		t.Fatalf("counter race across UTC midnight: %+v", s)
	}
}
