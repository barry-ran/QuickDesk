/**
 * ice-config-fetcher.js - ICE configuration fetcher
 *
 * Fetches time-limited TURN/STUN credentials from the signaling server
 * at /v1/ice-config (§2.2).
 */

const ICE_CONFIG_PATH = '/v1/ice-config';
const FETCH_TIMEOUT_MS = 3000;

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
            if (!signal?.aborted) console.warn('[IceConfigFetcher] Fetch failed:', e.message);
        }

        return [];
    }

    /** @private */
    async _fetchFromServer(signal) {
        const url = this._httpBaseUrl + ICE_CONFIG_PATH;
        console.log(`[IceConfigFetcher] Fetching from ${url}`);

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
                throw new Error(`HTTP ${resp.status}`);
            }

            const json = await resp.json();
            return this._parseIceConfig(json);
        } catch (e) {
            if (e.name === 'AbortError') {
                throw new Error('ICE config fetch timed out');
            }
            throw e;
        } finally {
            clearTimeout(timeoutId);
            signal?.removeEventListener('abort', abort);
        }
    }

    /** @private */
    _parseIceConfig(json) {
        // §2.2: server returns `ice_servers` (snake_case). Tolerate the
        // legacy `iceServers` key too in case some old deployments linger.
        const list = (json && (json.ice_servers || json.iceServers)) || [];
        if (!Array.isArray(list)) return [];

        return list.map(server => {
            const entry = { urls: server.urls };
            if (server.username) entry.username = server.username;
            if (server.credential) entry.credential = server.credential;
            return entry;
        });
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


