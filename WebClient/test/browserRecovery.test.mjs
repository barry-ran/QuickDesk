import test from 'node:test';
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { Session, SessionState } from '../js/protocol/session.js';
import { FloatingToolbar } from '../js/ui/floating-toolbar.js';
import { setLocale } from '../js/i18n.js';

globalThis.document = { addEventListener() {} };
const { RemoteDesktopApp } = await import('../js/remote-main.js');
delete globalThis.document;

class PeerConnection {
    constructor() {
        this.iceConnectionState = 'connected';
        this.connectionState = 'connected';
        this.signalingState = 'stable';
    }
    getStats() { return Promise.resolve(new Map()); }
    close() { this.connectionState = 'closed'; this.iceConnectionState = 'closed'; }
    ice(state) {
        this.iceConnectionState = state;
        this.oniceconnectionstatechange?.();
    }
}

class ControlChannel {
    constructor() { this.label = 'control'; this.readyState = 'connecting'; this.sent = []; }
    open() { this.readyState = 'open'; this.onopen?.(); }
    close() { this.readyState = 'closed'; this.onclose?.(); }
    send(data) {
        assert.equal(this.readyState, 'open');
        this.sent.push([...new Uint8Array(data)]);
    }
}

function fixture(t, connect) {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const dom = new JSDOM('<body><span id="connDot"></span><span id="connStatus"></span></body>', { url: 'https://quickdesk.test' });
    const globals = { window: dom.window, document: dom.window.document, navigator: dom.window.navigator,
        localStorage: dom.window.localStorage, RTCPeerConnection: PeerConnection };
    const previous = new Map(Object.keys(globals).map(key => [key, Object.getOwnPropertyDescriptor(globalThis, key)]));
    for (const [key, value] of Object.entries(globals)) Object.defineProperty(globalThis, key, { configurable: true, value });
    setLocale('en-US');
    t.mock.method(Session.prototype, 'connect', connect || function () {
        this._authenticated = true;
        this._createPeerConnection();
        this._setState(SessionState.CONNECTED);
        return Promise.resolve();
    });
    const app = new RemoteDesktopApp();
    app._log = () => {};
    app._setupSkillBridge = () => {};
    app._recordConnectionResult = () => {};
    app._startConnBarStats = () => {};
    app._stopConnBarStats = () => {};
    app.floatingToolbar = new FloatingToolbar(dom.window.document.body);
    app.floatingToolbar.addEventListener('action', event => app._handleToolbarAction(event.detail));
    t.after(() => {
        const session = app.session;
        app.session = null;
        session?.disconnect();
        app.dcHandler?.destroy();
        dom.window.close();
        for (const [key, descriptor] of previous) {
            if (descriptor) Object.defineProperty(globalThis, key, descriptor);
            else delete globalThis[key];
        }
    });
    return { app, dom,
        connect: () => app._connect('wss://quickdesk.test', 'test-device', 'test-code', 'test-token', [], 'H264'),
        channel() {
            const channel = new ControlChannel();
            app.session._emitEvent('datachannel', { channel });
            channel.open();
            return channel;
        },
    };
}

test('real app and Session repair an ICE stall without changing quality or replaying defaults', async t => {
    const { app, dom, connect, channel: makeChannel } = fixture(t);
    await connect();
    const channel = makeChannel();
    const settings = { ...app.floatingToolbar.settings };
    const initialMessages = channel.sent.length;
    app.session.pc.ice('disconnected');
    assert.equal(app.session.state, SessionState.RECOVERING);
    assert.equal(dom.window.document.getElementById('connStatus').textContent, 'Recovering connection…');
    t.mock.timers.tick(2000);
    assert.deepEqual(channel.sent.slice(initialMessages), [[114, 2, 24, 1]]);
    channel.onopen(); // A recovered control channel must not reset audio/quality.
    assert.equal(channel.sent.length, initialMessages + 1);
    app.session.pc.ice('connected');
    assert.equal(app.session.state, SessionState.CONNECTED);
    t.mock.timers.tick(30000);
    assert.equal(channel.sent.length, initialMessages + 1);
    assert.equal(dom.window.document.getElementById('connStatus').textContent, 'Connected');
    assert.deepEqual(app.floatingToolbar.settings, settings);
});

test('real Session bounds requests and surfaces a recovery timeout', async t => {
    const { app, dom, connect, channel: makeChannel } = fixture(t);
    await connect();
    const channel = makeChannel();
    const initialMessages = channel.sent.length;
    app.session.pc.ice('disconnected');
    t.mock.timers.tick(2000);
    t.mock.timers.tick(5000);
    assert.deepEqual(channel.sent.slice(initialMessages), [[114, 2, 24, 1], [114, 2, 32, 1]]);
    t.mock.timers.tick(5000);
    assert.equal(app.session.state, SessionState.FAILED);
    assert.equal(app.session.failureReason, 'RECOVERY_TIMEOUT');
    assert.match(dom.window.document.getElementById('connStatus').textContent, /Recovery timed out/);
    t.mock.timers.tick(30000);
    assert.equal(channel.sent.length, initialMessages + 2);
});

test('channel loss before escalation produces an unavailable failure and no SDP send', async t => {
    const { app, connect, channel: makeChannel } = fixture(t);
    await connect();
    const channel = makeChannel();
    const initialMessages = channel.sent.length;
    app.session.pc.ice('disconnected');
    t.mock.timers.tick(2000);
    channel.close();
    t.mock.timers.tick(5000);
    assert.equal(app.session.failureReason, 'RECOVERY_UNAVAILABLE');
    assert.deepEqual(channel.sent.slice(initialMessages), [[114, 2, 24, 1]]);
});

test('replacing the session cancels its timer and ignores old native events', async t => {
    const { app, dom, connect, channel: makeChannel } = fixture(t);
    await connect();
    const oldSession = app.session;
    const oldChannel = makeChannel();
    oldSession.pc.ice('disconnected');
    t.mock.timers.tick(2000);
    const oldCount = oldChannel.sent.length;
    await connect();
    const newChannel = makeChannel();
    const newCount = newChannel.sent.length;
    oldSession._emitEvent('stateChange', { newState: SessionState.FAILED });
    oldSession._emitEvent('datachannel', { channel: new ControlChannel() });
    t.mock.timers.tick(30000);
    assert.equal(app.session.state, SessionState.CONNECTED);
    assert.equal(dom.window.document.getElementById('connStatus').textContent, 'Connected');
    assert.equal(newChannel.sent.length, newCount);
    assert.equal(oldChannel.sent.length, oldCount);
});

test('both manual repair menu actions call the protocol without quality changes', async t => {
    const { app, dom, connect, channel: makeChannel } = fixture(t);
    await connect();
    const channel = makeChannel();
    const initialMessages = channel.sent.length;
    const settings = { ...app.floatingToolbar.settings };
    for (const label of ['Refresh connection route (ICE)', 'Renegotiate connection (SDP)']) {
        const item = [...dom.window.document.querySelectorAll('.menu-text')].find(node => node.textContent === label);
        assert.ok(item, `Missing repair menu item ${label}`);
        item.parentElement.click();
    }
    assert.deepEqual(channel.sent.slice(initialMessages), [[114, 2, 24, 1], [114, 2, 32, 1]]);
    assert.deepEqual(app.floatingToolbar.settings, settings);
});

test('late rejection from a replaced connect cannot fail the new session', async t => {
    let rejectFirst;
    let calls = 0;
    const { app, dom, connect } = fixture(t, function () {
        if (++calls === 1) return new Promise((_, reject) => { rejectFirst = reject; });
        this._authenticated = true;
        this._createPeerConnection();
        this._setState(SessionState.CONNECTED);
        return Promise.resolve();
    });
    const first = connect();
    await connect();
    rejectFirst(new Error('old connection failed'));
    await first;
    assert.equal(app.session.state, SessionState.CONNECTED);
    assert.equal(dom.window.document.getElementById('connStatus').textContent, 'Connected');
});
