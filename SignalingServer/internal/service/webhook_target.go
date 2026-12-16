package service

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var errWebhookBlocked = errors.New("webhook destination is not allowed")

type webhookTargets []netip.Prefix

func parseWebhookTargets(raw string) webhookTargets {
	var targets webhookTargets
	for _, entry := range strings.Split(raw, ",") {
		prefix, err := netip.ParsePrefix(strings.TrimSpace(entry))
		if err != nil {
			continue
		}
		for _, block := range []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7"} {
			parent := netip.MustParsePrefix(block)
			if parent.Contains(prefix.Addr()) && prefix.Bits() >= parent.Bits() {
				targets = append(targets, prefix.Masked())
				break
			}
		}
	}
	return targets
}

func (targets webhookTargets) allows(addr netip.Addr) bool {
	ip := addr.Unmap()
	if ip.Zone() != "" || !ip.IsGlobalUnicast() {
		return false
	}
	if ip.IsPrivate() {
		for _, prefix := range targets {
			if prefix.Contains(ip) {
				return true
			}
		}
		return false
	}
	// Restrict IPv6 to native global unicast. In particular, do not follow
	// translation prefixes to IPv4 local or metadata addresses.
	if ip.Is6() && !netip.MustParsePrefix("2000::/3").Contains(ip) {
		return false
	}
	for _, block := range []string{
		"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24",
		"198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4",
		"2001::/23", "2001:db8::/32", "2002::/16", "3fff::/20",
	} {
		if netip.MustParsePrefix(block).Contains(ip) {
			return false
		}
	}
	return true
}

func (targets webhookTargets) validURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || len(raw) > 500 || u.Hostname() == "" || u.User != nil ||
		u.Fragment != "" || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}
	if port := u.Port(); port != "" {
		if value, err := strconv.ParseUint(port, 10, 16); err != nil || value == 0 {
			return false
		}
	}
	if addr, err := netip.ParseAddr(u.Hostname()); err == nil {
		return targets.allows(addr)
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	return host != "localhost" && !strings.HasSuffix(host, ".localhost")
}

// Resolve at dial time, check each address, and dial its numeric value.
// Do not pass the hostname to a proxy or follow redirects to a new target.
func (targets webhookTargets) dial(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, errWebhookBlocked
	}
	ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	if err != nil {
		return nil, err
	}
	dialer := net.Dialer{Timeout: 4 * time.Second}
	last := errWebhookBlocked
	for _, ip := range ips {
		if !targets.allows(ip) {
			continue
		}
		conn, err := dialer.DialContext(ctx, network, net.JoinHostPort(ip.String(), port))
		if err == nil {
			return conn, nil
		}
		last = err
	}
	return nil, last
}

func (targets webhookTargets) client() *http.Client {
	return &http.Client{
		Transport: &http.Transport{
			DialContext: targets.dial, DisableKeepAlives: true, TLSHandshakeTimeout: 5 * time.Second,
			MaxResponseHeaderBytes: 64 << 10,
		},
		Timeout: 10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}
