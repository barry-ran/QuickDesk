/**
 * ice-config-fetcher.js - ICE configuration fetcher
 *
 * Fetches time-limited TURN/STUN credentials from the signaling server
 * at /v1/ice-config (§2.2).
 */

const ICE_CONFIG_PATH = '/v1/ice-config';
const FETCH_TIMEOUT_MS = 3000;
const ICE_URI = /^(stun|turn|turns):(\[[\da-f:.]+\]|[a-z\d._-]+)(?::(\d{1,5}))?(?:\?transport=(udp|tcp))?$/;
const MAX_TURN_USERNAME_BYTES = 509; // RFC 8489

// One bad URI makes RTCPeerConnection reject the entire configuration.
function normalizeIceUrl(value, hasCredentials) {
    if (typeof value !== 'string') return null;
    const url = value.trim().toLowerCase();
    const match = ICE_URI.exec(url);
    if (!match) return null;
    const [, scheme, host, port, transport] = match;
    if (port && (Number(port) === 0 || Number(port) > 65535)) return null;
    if (scheme === 'stun' ? !!transport : !hasCredentials) return null;
    if (scheme === 'turns' && transport === 'udp') return null;
    // Use the browser's IP parser without treating the ICE URI as an HTTP URL.
    if (host.startsWith('[')) {
        try {
            new URL('https://' + host);
        } catch {
            return null;
        }
    } else if (/^[\d.]+$/.test(host)) {
        const parts = host.split('.');
        if (parts.length !== 4 || parts.some(part => !part || part.length > 3 || Number(part) > 255)) return null;
    } else if (host.startsWith('.') || host.includes('..')) {
        return null;
    }
    return url;
}

// The same validation applies when a relay-only session selects the TURN
// alternatives from a mixed STUN/TURN entry.
export function normalizeIceServers(list, policy = 'all') {
    if (!Array.isArray(list)) return [];
    const servers = [];
    for (const server of list) {
        if (!server || typeof server !== 'object') continue;
        const { urls, username, credential } = server;
        const hasCredentials = typeof username === 'string' && username.trim() !== '' &&
            new TextEncoder().encode(username).length <= MAX_TURN_USERNAME_BYTES &&
            typeof credential === 'string' && credential.trim() !== '';
        const valid = (Array.isArray(urls) ? urls : [urls])
            .map(url => normalizeIceUrl(url, hasCredentials))
            .filter(url => url && (policy !== 'relay' || !url.startsWith('stun:')));
        if (!valid.length) continue;
        const entry = { urls: Array.isArray(urls) ? valid : valid[0] };
        if (valid.some(url => !url.startsWith('stun:'))) {
            entry.username = username;
            entry.credential = credential;
        }
        servers.push(entry);
    }
    return servers;
}

export class IceConfigFetcher {
    /**
     * @param {string} signalingWsUrl - WebSocket signaling server URL (ws:// or wss://)
     */
    constructor(signalingWsUrl) {
        this._httpBaseUrl = wsUrlToHttpUrl(signalingWsUrl);
    }

    /**
     * Fetch ICE server configuration from the signaling server.
     *
     * @returns {Promise<Array>} iceServers array for RTCPeerConnection
     */
    async getIceServers(signal) {
        try {
            const fetched = await this._fetchFromServer(signal);
            if (fetched && fetched.length > 0) {
                console.log(`[IceConfigFetcher] Fetched ${fetched.length} server(s) from signaling`);
                return [...fetched];
            }
        } catch (e) {
            if (!signal?.aborted) {
                // Fetch and JSON exceptions can contain the URL or credentials.
                const reason = e?.name === 'AbortError' ? 'timeout' : 'request or response error';
                console.warn('[IceConfigFetcher] Fetch failed:', reason);
            }
        }

        return [];
    }

    /** @private */
    async _fetchFromServer(signal) {
        const url = this._httpBaseUrl + ICE_CONFIG_PATH;

        const controller = new AbortController();
        const abort = () => controller.abort();
        if (signal?.aborted) abort();
        else signal?.addEventListener('abort', abort, { once: true });
        const timeoutId = setTimeout(abort, FETCH_TIMEOUT_MS);

        try {
            const resp = await fetch(url, {
                method: 'GET',
                signal: controller.signal,
                cache: 'no-store',
            });
            if (!resp.ok) {
                console.warn('[IceConfigFetcher] HTTP status:', resp.status);
                return [];
            }

            const json = await resp.json();
            // Self-hosted deployments may still use the legacy camelCase key.
            return normalizeIceServers(json?.ice_servers || json?.iceServers);
        } finally {
            clearTimeout(timeoutId);
            signal?.removeEventListener('abort', abort);
        }
    }
}

function wsUrlToHttpUrl(wsUrl) {
    let httpUrl = wsUrl;
    if (httpUrl.startsWith('wss://')) {
        httpUrl = 'https://' + httpUrl.slice(6);
    } else if (httpUrl.startsWith('ws://')) {
        httpUrl = 'http://' + httpUrl.slice(5);
    }
    while (httpUrl.endsWith('/')) {
        httpUrl = httpUrl.slice(0, -1);
    }
    return httpUrl;
}


