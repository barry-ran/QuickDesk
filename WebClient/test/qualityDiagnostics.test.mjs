import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createContext, runInContext } from 'node:vm';

// Execute the same JavaScript helper that QML imports; no duplicate classifier.
const context = createContext({});
runInContext(readFileSync(new URL('../../QuickDesk/qml/util/QualityDiagnostics.js', import.meta.url), 'utf8'), context);
const { diagnose } = context;
const now = 10000;
const sample = overrides => ({
    statsReceivedAtMs: now,
    captureMs: 4, encodeMs: 8, networkDelayMs: 20, decodeMs: 3, paintMs: 2,
    totalLatencyMs: 37, frameRate: 30, inputRoundtripMs: 50,
    ...overrides,
});

test('missing and initialized samples wait for a real timing event', () => {
    for (const stats of [null, {}, sample({ statsReceivedAtMs: undefined }), sample({ statsReceivedAtMs: 0 })])
        assert.equal(diagnose(stats, now).state, 'waiting');
});

test('fresh all-zero stage timings are unavailable rather than a good-quality claim', () => {
    const result = diagnose(sample({ captureMs: 0, encodeMs: 0, networkDelayMs: 0,
        decodeMs: 0, paintMs: 0, frameRate: 60, totalLatencyMs: 0 }), now);
    assert.equal(result.state, 'unavailable');
    assert.equal(result.stage, '');
    assert.equal(result.durationMs, null);
});

test('the largest measured stage is identified without adding overlapping total or RTT', () => {
    const result = diagnose(sample({ encodeMs: 45, totalLatencyMs: 2000, inputRoundtripMs: 3000 }), now);
    assert.equal(result.state, 'measured');
    assert.equal(result.stage, 'encodeMs');
    assert.equal(result.durationMs, 45);
});

test('each measured stage can be identified and zero-cost stages remain valid', () => {
    for (const key of ['captureMs', 'encodeMs', 'networkDelayMs', 'decodeMs', 'paintMs']) {
        const stats = sample({ captureMs: 0, encodeMs: 0, networkDelayMs: 0, decodeMs: 0, paintMs: 0, [key]: 12 });
        const result = diagnose(stats, now);
        assert.equal(result.state, 'measured');
        assert.equal(result.stage, key);
        assert.equal(result.durationMs, 12);
    }
});

test('a still desktop is not diagnosed from low frame rate', () => {
    const slowFps = diagnose(sample({ frameRate: 0 }), now);
    const highFps = diagnose(sample({ frameRate: 60 }), now);
    assert.equal(slowFps.state, highFps.state);
    assert.equal(slowFps.stage, highFps.stage);
    assert.equal(slowFps.durationMs, highFps.durationMs);
});

test('missing and invalid timings produce a partial breakdown, never a fabricated zero', () => {
    for (const invalid of [undefined, null, '25', NaN, Infinity, -1]) {
        const result = diagnose(sample({ encodeMs: invalid }), now);
        assert.equal(result.state, 'partial');
        assert.equal(result.stage, 'networkDelayMs');
        assert.equal(result.durationMs, 20);
    }
});

test('old samples stop identifying a current bottleneck even without incoming events', () => {
    assert.equal(diagnose(sample(), now + 5000).state, 'measured');
    const stale = diagnose(sample(), now + 5001);
    assert.equal(stale.state, 'stale');
    assert.equal(stale.stage, '');
    assert.equal(stale.durationMs, null);
    assert.equal(diagnose(sample(), now - 1).state, 'stale', 'a backwards wall clock cannot validate freshness');
});

test('classification does not mutate the received sample', () => {
    const stats = Object.freeze(sample());
    assert.doesNotThrow(() => diagnose(stats, now));
    assert.equal(stats.networkDelayMs, 20);
    assert.equal(Object.keys(stats).length, Object.keys(sample()).length);
});

test('the real QML stats handler preserves absent stages instead of fabricating zero', () => {
    const source = readFileSync(new URL('../../QuickDesk/qml/views/RemoteWindow.qml', import.meta.url), 'utf8');
    const start = source.indexOf('function onPerformanceStatsUpdated(');
    const end = source.indexOf('\n    }\n\n    // Monitor host capabilities', start);
    assert.ok(start >= 0 && end > start, 'Missing performance stats handler');
    const window = {
        performanceStatsMap: { device: { frameWidth: 1920, frameHeight: 1080, paintMs: 900 } },
        getPerformanceStats(device) { return this.performanceStatsMap[device]; },
        updateConnectionState() {},
        updatePerformanceStats() {},
    };
    const handlerContext = createContext({ remoteWindow: window });
    runInContext(source.slice(start, end), handlerContext);
    handlerContext.onPerformanceStatsUpdated('device', {
        captureMs: 2, encodeMs: 4, networkDelayMs: 8, decodeMs: 1,
    });
    const merged = window.performanceStatsMap.device;
    assert.equal(merged.paintMs, undefined);
    assert.equal(diagnose(merged, Date.now()).state, 'partial');
    assert.equal(diagnose(merged, Date.now()).durationMs, 8);
});
