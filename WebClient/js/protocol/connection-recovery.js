/** Bounded, per-session repair using the host's existing control messages. */
export class ConnectionRecovery {
    constructor({ isCurrent, getIceState, requestIceRestart, requestSdpRestart,
        onRecovering, onRecovered, onFailure, disconnectGraceMs = 2000, retryWaitMs = 5000 }) {
        Object.assign(this, { isCurrent, getIceState, requestIceRestart, requestSdpRestart,
            onRecovering, onRecovered, onFailure, disconnectGraceMs, retryWaitMs });
        this._timer = null;
        this._phase = 'idle';
        this._generation = 0;
    }

    observe(iceState) {
        if (!this.isCurrent()) { this.cancel(); return false; }
        if (iceState === 'connected' || iceState === 'completed') {
            if (this._phase !== 'idle') {
                this.cancel();
                this.onRecovered();
            }
            return false;
        }
        if (iceState !== 'disconnected' && iceState !== 'failed') return false;
        if (this._phase !== 'idle') return true;
        this._phase = 'grace';
        const generation = this._generation;
        this.onRecovering('waiting');
        if (generation !== this._generation || !this.isCurrent()) return false;
        this._schedule(iceState === 'failed' ? 0 : this.disconnectGraceMs, () => this._request('ice'));
        return true;
    }

    cancel() {
        clearTimeout(this._timer);
        this._timer = null;
        this._phase = 'idle';
        ++this._generation;
    }

    _schedule(delayMs, next) {
        const generation = this._generation;
        this._timer = setTimeout(() => {
            this._timer = null;
            if (generation !== this._generation) return;
            if (!this.isCurrent()) { this.cancel(); return; }
            const state = this.getIceState();
            if (state === 'connected' || state === 'completed') {
                this.cancel();
                this.onRecovered();
                return;
            }
            next();
        }, delayMs);
    }

    _request(kind) {
        this._phase = kind;
        // A remote request cannot repair an unwritable control channel. Do not
        // fabricate a client SDP offer without verified host support for it.
        let sent = false;
        const generation = this._generation;
        try {
            sent = kind === 'ice' ? this.requestIceRestart() : this.requestSdpRestart();
        } catch { /* the channel can close while a request is being sent */ }
        if (generation !== this._generation || !this.isCurrent()) return;
        if (!sent) { this._fail('RECOVERY_UNAVAILABLE'); return; }
        this.onRecovering(kind);
        this._schedule(this.retryWaitMs, () => {
            if (kind === 'ice') this._request('sdp');
            else this._fail('RECOVERY_TIMEOUT');
        });
    }

    _fail(reason) {
        this.cancel();
        this.onFailure(reason);
    }
}
