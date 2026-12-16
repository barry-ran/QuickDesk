// Fixed labels and relative times only. No raw server messages, SDP, device
// identifiers, credentials, or addresses belong in the diagnostic summary.
const phases = new Set(['ICE_CONFIG','CONNECTING','INITIATING','ACCEPTING','AUTHENTICATING',
    'CONNECTED','FIRST_FRAME','NO_FRAME','CLOSED','FAILED','AUTHORIZED']);
export class ConnectionPhases {
    constructor(now = () => performance.now()) {
        this.now = now;
        this.started = now();
        this.entries = [];
    }
    mark(phase) {
        if (!phases.has(phase) || this.entries.at(-1)?.phase === phase) return;
        this.entries.push({ phase, elapsed: Math.round(this.now() - this.started) });
        if (this.entries.length > 24) this.entries.shift();
    }
    summary(label) {
        return this.entries.map(({phase, elapsed}) => label(phase) + ' · ' + elapsed + ' ms').join('\n');
    }
}
