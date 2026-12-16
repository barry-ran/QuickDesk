package service

import (
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	apiWindowSeconds     = 300
	apiTrendBuckets      = 10
	SlowRequestThreshold = time.Second
)

// APIWindow holds completed application HTTP calls for this process. Times
// refer to the response, not the arrival of the request. Trend is oldest first.
type APIWindow struct {
	APIStats
	WindowSeconds   int                       `json:"window_seconds"`
	ObservedSeconds int64                     `json:"observed_seconds"`
	SlowThresholdMS int64                     `json:"slow_threshold_ms"`
	RPS             float64                   `json:"rps"`
	Trend           [apiTrendBuckets]APITrend `json:"trend"`
	Endpoints       []APIEndpoint             `json:"endpoints"`
}

type APITrend struct {
	Requests     int64 `json:"requests"`
	ServerErrors int64 `json:"server_errors"`
}

type APIEndpoint struct {
	Method string `json:"method"`
	Path   string `json:"path"`
	APIStats
}

type APIStats struct {
	Requests        int64   `json:"requests"`
	Failed          int64   `json:"failed"`
	ClientErrors    int64   `json:"client_errors"`
	ServerErrors    int64   `json:"server_errors"`
	ServerErrorRate float64 `json:"server_error_rate"` // percent, 0..100
	SlowRequests    int64   `json:"slow_requests"`
	AverageMS       float64 `json:"avg_ms"`
	MaxMS           float64 `json:"max_ms"`
}

type apiRoute struct {
	method string
	path   string
}

type apiCounters struct {
	requests     int64
	clientErrors int64
	serverErrors int64
	slowRequests int64
	latency      time.Duration
	maxLatency   time.Duration
}

// One bounded ring per registered route. No request path, identifier, query
// string, or per-request sample is retained. Empty seconds expire on read.
type apiSeries [apiWindowSeconds]struct {
	second int64
	apiCounters
}

type httpMetrics struct {
	mu      sync.Mutex
	now     func() time.Time
	started int64
	day     int64
	today   int64
	routes  map[apiRoute]*apiSeries
}

func (h *httpMetrics) rollDay() int64 {
	now := h.now()
	if day := dayKey(now.UTC()); day != h.day {
		h.day = day
		h.today = 0
	}
	return now.Unix()
}

// RecordHTTPRequest keeps the path-only daily counter for existing callers.
func (m *MetricsService) RecordHTTPRequest(path string) {
	m.RecordHTTPResult(path, "", "", 0, 0)
}

// RecordHTTPResult accepts a router template for route. The original path
// is used solely for backward-compatible UTC day totals (all /v1/ calls).
func (m *MetricsService) RecordHTTPResult(path, method, route string, status int, elapsed time.Duration) {
	if m == nil || !strings.HasPrefix(path, "/v1/") {
		return
	}
	h := &m.http
	h.mu.Lock()
	defer h.mu.Unlock()
	second := h.rollDay()
	h.today++

	if method == "" || method == http.MethodOptions || !strings.HasPrefix(route, "/v1/") ||
		strings.HasPrefix(route, "/v1/admin/") || route == "/v1/admin" ||
		strings.HasPrefix(route, "/v1/realtime/") || route == "/v1/realtime" {
		return
	}
	key := apiRoute{method, route}
	series := h.routes[key]
	if series == nil {
		series = &apiSeries{}
		h.routes[key] = series
	}
	bucket := &series[second%apiWindowSeconds]
	if bucket.second != second {
		bucket.second = second
		bucket.apiCounters = apiCounters{}
	}
	bucket.requests++
	if status >= 400 && status < 500 {
		bucket.clientErrors++
	}
	if status >= 500 && status < 600 {
		bucket.serverErrors++
	}
	if elapsed >= SlowRequestThreshold {
		bucket.slowRequests++
	}
	bucket.latency += elapsed
	bucket.maxLatency = max(bucket.maxLatency, elapsed)
}

func (s *apiCounters) add(batch apiCounters) {
	s.requests += batch.requests
	s.clientErrors += batch.clientErrors
	s.serverErrors += batch.serverErrors
	s.slowRequests += batch.slowRequests
	s.latency += batch.latency
	s.maxLatency = max(s.maxLatency, batch.maxLatency)
}

func (s apiCounters) summary() APIStats {
	if s.requests == 0 {
		return APIStats{}
	}
	return APIStats{
		Requests:        s.requests,
		Failed:          s.clientErrors + s.serverErrors,
		ClientErrors:    s.clientErrors,
		ServerErrors:    s.serverErrors,
		ServerErrorRate: 100 * float64(s.serverErrors) / float64(s.requests),
		SlowRequests:    s.slowRequests,
		AverageMS:       float64(s.latency) / float64(time.Millisecond) / float64(s.requests),
		MaxMS:           float64(s.maxLatency) / float64(time.Millisecond),
	}
}

func (h *httpMetrics) snapshot() (int64, APIWindow) {
	h.mu.Lock()
	second := h.rollDay()
	today := h.today
	window := APIWindow{
		WindowSeconds:   apiWindowSeconds,
		ObservedSeconds: min(apiWindowSeconds, max(1, second-h.started+1)),
		SlowThresholdMS: SlowRequestThreshold.Milliseconds(),
		Endpoints:       make([]APIEndpoint, 0, len(h.routes)),
	}
	var total apiCounters
	for route, series := range h.routes {
		var stats apiCounters
		for i := range series {
			bucket := &series[i]
			age := second - bucket.second
			if bucket.requests == 0 || age < 0 || age >= apiWindowSeconds {
				continue
			}
			stats.add(bucket.apiCounters)
			trend := &window.Trend[apiTrendBuckets-1-age/(apiWindowSeconds/apiTrendBuckets)]
			trend.Requests += bucket.requests
			trend.ServerErrors += bucket.serverErrors
		}
		if stats.requests > 0 {
			total.add(stats)
			window.Endpoints = append(window.Endpoints, APIEndpoint{
				Method: route.method, Path: route.path, APIStats: stats.summary(),
			})
		}
	}
	h.mu.Unlock()

	window.APIStats = total.summary()
	window.RPS = float64(total.requests) / float64(window.ObservedSeconds)
	sort.Slice(window.Endpoints, func(i, j int) bool {
		a, b := window.Endpoints[i], window.Endpoints[j]
		if a.Requests != b.Requests {
			return a.Requests > b.Requests
		}
		if a.Path != b.Path {
			return a.Path < b.Path
		}
		return a.Method < b.Method
	})
	return today, window
}
