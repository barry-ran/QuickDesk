import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const base = new URL('../../', import.meta.url);
const main = readFileSync(new URL('QuickDesk/qml/views/MainWindow.qml', base), 'utf8');
const remote = readFileSync(new URL('QuickDesk/qml/views/RemoteWindow.qml', base), 'utf8');
const view = readFileSync(new URL('QuickDesk/qml/quickdeskcomponent/RemoteDesktopView.qml', base), 'utf8');
function body(source, marker) {
    const markerAt = source.indexOf(marker);
    assert.notEqual(markerAt, -1, marker);
    const begin = source.indexOf('{', markerAt);
    let depth = 1, quote = '', line = false, block = false;
    for (let i = begin + 1; i < source.length; ++i) {
        const c = source[i], n = source[i + 1];
        if (line) { if (c === '\n') line = false; continue; }
        if (block) { if (c === '*' && n === '/') { block = false; ++i; } continue; }
        if (quote) { if (c === '\\') { ++i; continue; } if (c === quote) quote = ''; continue; }
        if (c === '/' && n === '/') { line = true; ++i; continue; }
        if (c === '/' && n === '*') { block = true; ++i; continue; }
        if (c === '"' || c === "'" || c === '`') { quote = c; continue; }
        if (c === '{') ++depth;
        if (c === '}' && --depth === 0) return source.slice(begin + 1, i);
    }
    throw new Error('Unclosed handler');
}
const handler = (source, marker, scope, args = '') => new Function('scope', args, `with(scope) { ${body(source, marker)} }`).bind(null, scope);
const quiet = { log() {}, warn() {}, error() {} };
function mainFixture() {
    const deferred = [], created = [];
    const scope = {
        remoteWindow: null, emergencyStopActive: false, console: quiet,
        mainController: { clientManager: {}, deviceId: 'local', releaseRemoteViewResources() { ++scope.releases; } },
        releases: 0, Component: { Ready: 1, Error: 2 },
        Qt: {
            callLater: fn => deferred.push(fn), binding: fn => fn,
            createComponent: () => ({
                status: 1,
                createObject: (parent, properties) => {
                    assert.equal(parent, null);
                    const window = {
                        ...properties, connectionModel: { indexOf: () => -1 }, currentTabIndex: 0,
                        addConnection() {}, show() {}, raise() {}, requestActivate() {},
                        destroy() { ++window.destroyed; }, destroyed: 0,
                        closing: { connect: callback => { window.closeCallback = callback; } },
                    };
                    created.push(window);
                    return window;
                },
            }),
        },
    };
    scope.root = scope;
    scope.disposeRemoteWindow = handler(main, 'function disposeRemoteWindow(', scope, 'window');
    scope.showRemoteWindow = handler(main, 'function showRemoteWindow(', scope, 'deviceId, allowPendingConnection');
    return { scope, deferred, created, flush() { while (deferred.length) deferred.shift()(); } };
}

test('closing destroys only the captured old window even when a replacement opens first', () => {
    const { scope, deferred, created, flush } = mainFixture();
    assert.equal(scope.showRemoteWindow('a', true), true);
    const old = created[0];
    old.closeCallback({ accepted: true });
    assert.equal(scope.remoteWindow, null);
    assert.equal(old.destroyed, 0);
    assert.equal(deferred.length, 1);
    assert.equal(scope.showRemoteWindow('b', true), true);
    const replacement = created[1];
    old.closeCallback({ accepted: true });
    assert.equal(deferred.length, 1, 'repeated close schedules destruction once');
    flush();
    assert.equal(scope.remoteWindow, replacement);
    assert.equal(old.destroyed, 1);
    assert.equal(replacement.destroyed, 0);
    assert.equal(scope.releases, 1);
});

test('a rejected close preserves the existing window', () => {
    const { scope, created, deferred } = mainFixture();
    scope.showRemoteWindow('a', true);
    created[0].closeCallback({ accepted: false });
    assert.equal(scope.remoteWindow, created[0]);
    assert.equal(deferred.length, 0);
});

test('emergency stop display survives window recreation and follows later changes', () => {
    const { scope, created, flush } = mainFixture();
    const activate = handler(main, 'function onTrustEmergencyStopActivated(', scope, 'reason');
    const deactivate = handler(main, 'function onTrustEmergencyStopDeactivated(', scope);
    scope.showRemoteWindow('a', true);
    activate('manual');
    assert.equal(created[0].emergencyStopActive(), true);
    created[0].closeCallback({ accepted: true });
    flush();
    scope.showRemoteWindow('b', true);
    assert.equal(created[1].emergencyStopActive(), true);
    deactivate();
    assert.equal(created[1].emergencyStopActive(), false);
    assert.doesNotMatch(remote, /remoteWindow\.emergencyStopActive\s*=/, 'window must retain the live binding');
});

function remoteFixture(ids = ['a', 'b', 'c']) {
    const rows = [...ids], calls = [], deferred = [];
    const scope = {
        connectionModel: {
            get count() { return rows.length; }, deviceIdAt: i => rows[i],
            clear: () => rows.splice(0), removeConnection: i => rows.splice(i, 1),
        },
        closingWindow: false, closingConnections: {}, currentTabIndex: 0, transferViewReady: true,
        performanceStatsMap: Object.fromEntries(ids.map(id => [id, { frameWidth: 1920 }])),
        displayListMap: Object.fromEntries(ids.map(id => [id, { displays: [id] }])), displayListVersion: 0,
        virtualDisplayMap: Object.fromEntries(ids.map(id => [id, [id]])), virtualDisplayVersion: 0,
        mainController: {
            disconnectFromRemoteHost: id => { assert.equal(rows.includes(id), false); calls.push(['disconnect', id]); },
            releaseRemoteViewResources: () => calls.push(['release']),
            resolveConfirmation: (...args) => calls.push(['confirmation', ...args]),
        },
        clientManager: { disconnectFromHost: id => calls.push(['fallback', id]) },
        fileDialog: { targetDeviceId: 'a', close: () => calls.push(['dialog-close']) },
        fileTransferDrawer: { close: () => calls.push(['drawer-close']) },
        trustDialog: { showing: true, confirmationId: 'pending', hide: () => calls.push(['trust-hide']) },
        close: () => calls.push(['window-close']),
        console: quiet, Qt: { callLater: fn => deferred.push(fn) },
    };
    scope.remoteWindow = scope;
    scope.removeConnection = handler(remote, 'function removeConnection(', scope, 'index');
    scope.closeConnection = handler(remote, 'function closeConnection(', scope, 'index, needDisconnect');
    return { scope, rows, calls, deferred };
}

test('window close snapshots and disconnects every tab once after removing delegates', () => {
    const { scope, rows, calls } = remoteFixture();
    const close = handler(remote, 'onClosing: function(close)', scope, 'close');
    close({ accepted: true });
    close({ accepted: true });
    assert.deepEqual(rows, []);
    assert.deepEqual(calls.filter(c => c[0] === 'disconnect'), [['disconnect', 'a'], ['disconnect', 'b'], ['disconnect', 'c']]);
    assert.deepEqual(calls.filter(c => c[0] === 'fallback'), []);
    assert.equal(scope.transferViewReady, false);
    assert.equal(scope.fileDialog.targetDeviceId, '');
    assert.deepEqual(scope.performanceStatsMap, {});
    assert.deepEqual(scope.displayListMap, {});
    assert.deepEqual(scope.virtualDisplayMap, {});
    assert.deepEqual(calls.find(c => c[0] === 'confirmation'), ['confirmation', 'pending', false, 'session-window-closed']);
});

test('tab close prunes only its metadata and delegates controller cancellation', () => {
    const { scope, rows, calls, deferred } = remoteFixture();
    scope.closeConnection(1);
    assert.deepEqual(rows, ['a', 'c']);
    for (const map of ['performanceStatsMap', 'displayListMap', 'virtualDisplayMap'])
        assert.deepEqual(Object.keys(scope[map]), ['a', 'c']);
    assert.deepEqual(calls, [['disconnect', 'b']]);
    deferred.shift()();
    assert.deepEqual(calls.at(-1), ['release']);
    assert.equal(scope.displayListVersion, 1);
    assert.equal(scope.virtualDisplayVersion, 1);
});

test('standalone window retains its ClientManager fallback; passive close never disconnects twice', () => {
    const { scope, calls } = remoteFixture(['a', 'b']);
    scope.mainController = null;
    scope.closeConnection(0);
    scope.closeConnection(0, false);
    assert.deepEqual(calls, [['fallback', 'a'], ['window-close']]);
});

test('terminal state, removal, and view destruction release frame output', () => {
    const calls = [];
    const scope = { root: { deviceId: 'a', releaseRemoteInput: () => calls.push('input') }, frameProvider: { clear: () => calls.push('clear') } };
    const state = handler(view, 'function onConnectionStateChanged(', scope, 'deviceId, state, hostInfo');
    const removed = handler(view, 'function onConnectionRemoved(', scope, 'deviceId');
    state('b', 'disconnected', {}); state('a', 'connected', {});
    assert.deepEqual(calls, []);
    state('a', 'disconnected', {}); state('a', 'failed', {}); removed('a');
    assert.deepEqual(calls, ['input', 'clear', 'input', 'clear', 'clear']);
    assert.match(body(view, 'Component.onDestruction:'), /frameProvider\.clear\(\)/);
    assert.match(view, /id: remoteCursor\s+cache: false/);
});
