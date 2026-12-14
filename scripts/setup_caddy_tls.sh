#!/bin/bash
# TLS reverse proxy for QuickDesk signaling (wss:// in front of plain ws://).
# Caddy generates an internal CA and issues a certificate for the LAN IP.
set -e

SERVER_ADDR="${1:-192.168.1.14:8443}"

cat > /etc/caddy/Caddyfile <<EOF
{
    # Do not try to obtain public ACME certs for a bare LAN IP.
    auto_https disable_redirects
}

https://$SERVER_ADDR {
    tls internal
    reverse_proxy 127.0.0.1:8000
}
EOF

systemctl restart caddy
sleep 2
systemctl is-active caddy

# Locate the internal CA root certificate for distribution to clients.
find /var/lib/caddy/.local/share/caddy -name "*.crt" -path "*root*" 2>/dev/null | head -3
