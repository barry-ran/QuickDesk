import test from 'node:test';
import assert from 'node:assert/strict';
import { ConnectionRecovery } from '../js/protocol/connection-recovery.js';

function fixture(t, { iceWritable = true, sdpWritable = true } = {}) {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const events = [];
    let current = true;
    let iceState = 'disconnected';
    const recovery = new ConnectionRecovery({
        isCurrent: () => current,
        getIceState: () => iceState,
        requestIceRestart: () => { events.push('ice'); return iceWritable; },
        requestSdpRestart: () => { events.push('sdp'); return sdpWritable; },
        onRecovering: phase => events.push(`phase:${phase}`),
        onRecovered: () => events.push('connected'),
        onFailure: reason => { current = false; events.push(reason); },
    });
    t.after(() => recovery.cancel());
    return { recovery, events,
        setIceState(value) { iceState = value; },
        replaceSession() { current = false; },
    };
}

test('transient disconnect recovers during grace without sending a request', t => {
    const { recovery, events, setIceState } = fixture(t);
    recovery.observe('disconnected');
    t.mock.timers.tick(1999);
    assert.deepEqual(events, ['phase:waiting']);
    setIceState('connected');
    recovery.observe('connected');
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting', 'connected']);
});

test('one outage permits one ICE request, one SDP escalation, then an explicit timeout', t => {
    const { recovery, events } = fixture(t);
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    assert.deepEqual(events, ['phase:waiting', 'ice', 'phase:ice']);
    for (let i = 0; i < 20; ++i) recovery.observe('failed');
    t.mock.timers.tick(4999);
    assert.equal(events.includes('sdp'), false);
    t.mock.timers.tick(1);
    assert.deepEqual(events.slice(-2), ['sdp', 'phase:sdp']);
    t.mock.timers.tick(5000);
    assert.equal(events.at(-1), 'RECOVERY_TIMEOUT');
    for (let i = 0; i < 20; ++i) recovery.observe('disconnected');
    t.mock.timers.tick(30000);
    assert.equal(events.filter(value => value === 'ice').length, 1);
    assert.equal(events.filter(value => value === 'sdp').length, 1);
});

test('a real connected event cancels escalation after the ICE request', t => {
    const { recovery, events, setIceState } = fixture(t);
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    setIceState('completed');
    recovery.observe('completed');
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting', 'ice', 'phase:ice', 'connected']);
});

test('an unwritable control path fails explicitly and never claims local ICE-offer support', t => {
    const { recovery, events } = fixture(t, { iceWritable: false });
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting', 'ice', 'RECOVERY_UNAVAILABLE']);
});

test('SDP escalation also requires a writable control path', t => {
    const { recovery, events } = fixture(t, { sdpWritable: false });
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    t.mock.timers.tick(5000);
    assert.deepEqual(events.slice(-2), ['sdp', 'RECOVERY_UNAVAILABLE']);
    t.mock.timers.tick(30000);
    assert.equal(events.filter(value => value === 'sdp').length, 1);
});

test('cancelling a session removes both grace and escalation work', t => {
    const { recovery, events } = fixture(t);
    recovery.observe('disconnected');
    recovery.cancel();
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting']);
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    recovery.cancel();
    const count = events.length;
    t.mock.timers.tick(30000);
    assert.equal(events.length, count);
});

test('callbacks belonging to a replaced session cannot touch the new session', t => {
    const { recovery, events, replaceSession } = fixture(t);
    recovery.observe('disconnected');
    replaceSession();
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting']);
});

test('synchronous recovery during send cannot re-arm an expired generation', t => {
    const { recovery, events, setIceState } = fixture(t);
    recovery.requestIceRestart = () => {
        events.push('ice');
        setIceState('connected');
        recovery.observe('connected');
        return true;
    };
    recovery.observe('disconnected');
    t.mock.timers.tick(2000);
    t.mock.timers.tick(30000);
    assert.deepEqual(events, ['phase:waiting', 'ice', 'connected']);
});
