import assert from 'node:assert/strict';
import test from 'node:test';

const canonicalMime = 'text/plain; charset=UTF-8';

function deferred() {
    let resolve, reject;
    const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
    return { promise, resolve, reject };
}

async function fixture(t) {
    // Isolate page-scoped state, while allowing multiple sessions in one test.
    const { ClipboardHandler } = await import(`../js/input/clipboard-handler.js?${encodeURIComponent(t.name)}`);
    const window = new EventTarget();
    for (const [name, value] of Object.entries({
        window, document: { hasFocus: () => state.focus },
        navigator: { clipboard: {
            readText: () => state.read(),
            writeText: text => state.write(text),
        } },
    })) {
        const previous = Object.getOwnPropertyDescriptor(globalThis, name);
        Object.defineProperty(globalThis, name, { value, configurable: true });
        t.after(() => previous ? Object.defineProperty(globalThis, name, previous) : delete globalThis[name]);
    }
    const state = {
        focus: true, text: 'local', written: [],
        read: async () => state.text,
        write: async text => { state.written.push(text); state.text = text; },
    };
    const newSession = () => {
        const transport = new EventTarget();
        const sent = [];
        transport.sendClipboardEvent = ({ mimeType, data }) => {
            sent.push([mimeType, new TextDecoder().decode(data)]);
            return true;
        };
        const handler = new ClipboardHandler(transport);
        handler.enable();
        t.after(() => handler.destroy());
        const incoming = (value, mimeType = canonicalMime) => handler._onRemoteClipboard({
            detail: { mimeType, data: typeof value === 'string' ? new TextEncoder().encode(value) : value },
        });
        return { handler, transport, sent, incoming };
    };
    return { state, newSession, window };
}

test('asynchronous poll cannot resend a value sampled before an inbound change', async t => {
    const { state, newSession } = await fixture(t);
    const session = newSession();
    const reading = deferred();
    state.read = () => reading.promise;
    const poll = session.handler._pollClipboard();
    await session.incoming('remote\r\nvalue');
    reading.resolve('local');
    await poll;
    state.read = async () => 'remote\nvalue';
    await session.handler._pollClipboard();
    assert.deepEqual(session.sent, []);
    assert.deepEqual(state.written, ['remote\r\nvalue']);
    state.read = async () => 'fresh local';
    await session.handler._pollClipboard();
    assert.deepEqual(session.sent, [[canonicalMime, 'fresh local']]);
});

test('only latest queued remote write survives and polling cannot echo intermediate clipboard values', async t => {
    const { state, newSession } = await fixture(t);
    const session = newSession();
    const first = deferred();
    state.write = async text => {
        state.written.push(text);
        if (text === 'first') await first.promise;
        state.text = text;
    };
    const drain = session.incoming('first', 'text/plain');
    await Promise.resolve();
    session.incoming('second');
    session.incoming('third');
    await session.handler._pollClipboard();
    first.resolve();
    await drain;
    await session.handler._pollClipboard();
    assert.deepEqual(state.written, ['first', 'third']);
    assert.deepEqual(session.sent, []);
});

test('teardown discards queued writes and a previous session in-flight write cannot echo into a new session', async t => {
    const { state, newSession } = await fixture(t);
    const session = newSession();
    const first = deferred();
    state.write = async text => {
        if (text === 'first') await first.promise;
        state.written.push(text);
        state.text = text;
    };
    const drain = session.incoming('first');
    await Promise.resolve();
    session.incoming('queued stale');
    session.handler.destroy();
    const replacement = newSession();
    first.resolve();
    await drain;
    await replacement.handler._pollClipboard();
    assert.deepEqual(state.written, ['first']);
    assert.deepEqual(replacement.sent, []);
});

test('invalid inbound updates do not replace local clipboard; denied writes do not poison deduplication', async t => {
    const { state, newSession } = await fixture(t);
    const session = newSession();
    for (const value of ['', 'a\0b', new Uint8Array([0xff]), new Uint8Array(1024 * 1024 + 1)]) {
        await session.incoming(value);
    }
    await session.incoming('rich', 'text/html');
    assert.deepEqual(state.written, []);
    state.write = async () => { throw Error('clipboard permission denied'); };
    await session.incoming('local');
    await session.handler._pollClipboard();
    assert.deepEqual(session.sent, [[canonicalMime, 'local']]);
});

test('blur fences pending reads even after focus returns; explicit paste still sends unchanged text', async t => {
    const { state, newSession, window } = await fixture(t);
    const session = newSession();
    const reading = deferred();
    state.read = () => reading.promise;
    const poll = session.handler._pollClipboard();
    state.focus = false;
    window.dispatchEvent(new Event('blur'));
    await session.incoming('ignore unfocused');
    state.focus = true;
    reading.resolve('stale');
    await poll;
    assert.deepEqual(session.sent, []);
    await session.incoming('remote text');
    session.handler.syncText('remote text');
    session.handler.syncText('remote text');
    session.handler.syncText('');
    assert.deepEqual(session.sent, [[canonicalMime, 'remote text'], [canonicalMime, 'remote text']]);
});

test('temporary channel unavailability does not mark unsent text as synchronized', async t => {
    const { newSession } = await fixture(t);
    const session = newSession();
    const send = session.transport.sendClipboardEvent;
    session.transport.sendClipboardEvent = () => false;
    await session.handler._pollClipboard();
    session.transport.sendClipboardEvent = send;
    await session.handler._pollClipboard();
    await session.handler._pollClipboard();
    assert.deepEqual(session.sent, [[canonicalMime, 'local']]);
});
