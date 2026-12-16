/**
 * Plain-text clipboard synchronization for the remote control page.
 */

// One OS clipboard is shared by successive sessions on this page. A browser
// write already in progress cannot be cancelled when a session disconnects.
const systemClipboard = {
    draining: null,
    queued: null,
    revision: 0,
    remoteText: null,
};
const utf8Mime = 'text/plain; charset=UTF-8';
import { PngAssembly, pngParts } from './png-clipboard.js';
const maxTextBytes = 1024 * 1024;
const plainTextMime = /^text\/plain(?:\s*;\s*charset\s*=\s*(?:"utf-8"|utf-8))?$/i;
const fingerprint = text => text.replace(/\r\n/g, '\n');

export class ClipboardHandler {
    constructor(dataChannelHandler) {
        this.dcHandler = dataChannelHandler;
        this._enabled = false;
        this._png = new PngAssembly();
        this._lastSentText = null;
        this._pollInterval = null;
        this._pollInFlight = null;
        this._generation = 0;
        this._observation = 0;
        this._blurListener = () => { this._observation++; };
        this._remoteClipboardListener = event => this._onRemoteClipboard(event);
    }

    enable() {
        if (this._enabled) return;
        this._enabled = true;
        this._generation++;
        this._lastSentText = null;
        this.dcHandler.addEventListener('clipboardEvent', this._remoteClipboardListener);
        globalThis.window?.addEventListener('blur', this._blurListener);
        this._pollInterval = setInterval(() => this._pollClipboard(), 1000);
    }

    disable() {
        this._png = new PngAssembly();
        if (!this._enabled) return;
        this._enabled = false;
        this._generation++;
        this._pollInFlight = null;
        this.dcHandler.removeEventListener('clipboardEvent', this._remoteClipboardListener);
        globalThis.window?.removeEventListener('blur', this._blurListener);

        if (this._pollInterval !== null) {
            clearInterval(this._pollInterval);
            this._pollInterval = null;
        }
    }

    _isCurrent(generation) {
        return this._enabled && generation === this._generation;
    }

    async _pollClipboard() {
        if (!this._enabled || this._pollInFlight || systemClipboard.draining || !document.hasFocus()) return;
        const generation = this._generation;
        const revision = systemClipboard.revision;
        const observation = this._observation;
        const token = {};
        this._pollInFlight = token;

        try {
            const text = await navigator.clipboard.readText();
            if (!this._isCurrent(generation) || revision !== systemClipboard.revision ||
                systemClipboard.draining || observation !== this._observation || !document.hasFocus()) return;

            const currentText = fingerprint(text);
            if (currentText === systemClipboard.remoteText) return;
            // Once a different value is observed, don't permanently suppress
            // a real local copy that happens to match an older remote value.
            systemClipboard.remoteText = null;
            if (currentText !== this._lastSentText && this._sendToRemote(text)) {
                this._lastSentText = currentText;
            }
        } catch (_) {
            // Clipboard reads may be denied or unavailable while unfocused.
        } finally {
            if (this._pollInFlight === token) this._pollInFlight = null;
        }
    }

    syncText(text) {
        if (!this._enabled) return;
        // Browser paste is an explicit user request, including when text
        // matches a previous send or the most recent inbound clipboard value.
        this._observation++;
        if (this._sendToRemote(text)) this._lastSentText = fingerprint(text);
    }

    _sendToRemote(text) {
        if (typeof text !== 'string' || !text || text.length > maxTextBytes || text.includes('\0')) return false;
        const data = new TextEncoder().encode(text);
        if (data.length > maxTextBytes) return false;
        try {
            return this.dcHandler.sendClipboardEvent({ mimeType: utf8Mime, data }) !== false;
        } catch (_) {
            // The DataChannel can close between the readiness check and send.
            return false;
        }
    }

    async syncPNG(file) {
        if (!this._enabled || !this.dcHandler.supportsPNG || file.size > 4 * 1024 * 1024) return false;
        const generation = this._generation;
        const parts = pngParts(new Uint8Array(await file.arrayBuffer()));
        if (!parts.length || !this._isCurrent(generation) || !document.hasFocus()) return false;
        return parts.every(part => this.dcHandler.sendClipboardEvent(part));
    }

    _onRemoteClipboard(event) {
        if (!this._enabled || !document.hasFocus()) return;
        const { mimeType, data } = event.detail || {};
        if (this.dcHandler.supportsPNG) {
            const png = this._png.push({ mimeType, data });
            if (png && globalThis.ClipboardItem && navigator.clipboard?.write) {
                const item = new ClipboardItem({ 'image/png': new Blob([png], { type: 'image/png' }) });
                navigator.clipboard.write([item]).catch(() => {});
                return;
            }
        }
        if (!plainTextMime.test(mimeType || '') || !data?.byteLength || data.byteLength > maxTextBytes) return;

        let text;
        try {
            text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(data);
        } catch (_) {
            return;
        }
        if (!text || text.includes('\0')) return;

        const generation = this._generation;
        const observation = this._observation;
        ++systemClipboard.revision;
        systemClipboard.queued = async () => {
            if (!this._isCurrent(generation) ||
                observation !== this._observation || !document.hasFocus()) return;

            try {
                await navigator.clipboard.writeText(text);
                // Only a successful OS write becomes a value to ignore. This
                // also covers a previous session's uncancellable in-flight write.
                systemClipboard.remoteText = fingerprint(text);
                if (this._isCurrent(generation)) this._lastSentText = null;
            } catch (_) {
                // Failed writes must not block later local copies or remote writes.
            }
        };

        if (!systemClipboard.draining) {
            systemClipboard.draining = Promise.resolve().then(async () => {
                // Retain at most one pending write and skip intermediate values.
                while (systemClipboard.queued) {
                    const write = systemClipboard.queued;
                    systemClipboard.queued = null;
                    await write();
                }
                systemClipboard.draining = null;
            });
        }
        return systemClipboard.draining;
    }

    destroy() {
        this.disable();
    }
}
