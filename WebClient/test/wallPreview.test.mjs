import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate as flush } from 'node:timers/promises'
import { JSDOM } from 'jsdom'
import { decodeControlMessage } from '../js/protocol/protobuf-messages.js'
import { Session, SessionState } from '../js/protocol/session.js'
import { WebSocketTransport } from '../js/signaling/websocket-transport.js'

const { window } = new JSDOM('', { url: 'https://wall.test/' })
Object.defineProperty(globalThis, 'localStorage', { value: window.localStorage })
localStorage.setItem('quickdesk_signaling_url', 'wss://signal.test')
globalThis.document = window.document
globalThis.XMLSerializer = window.XMLSerializer
globalThis.MediaStream = class {
  constructor(tracks) { this.tracks = tracks }
}
const { startWallPreview } = await import('../src/utils/wallPreview.js')

function preview(t, deviceId = 'one', accessCode = 'code-one') {
  const errors = [], streams = []
  const stop = startWallPreview({
    deviceId, accessCode,
    onStream: stream => streams.push(stream),
    onError: error => errors.push(error),
  })
  t.after(stop)
  return { errors, streams, stop }
}

test('parallel tiles use separate verification, signaling and video-only streams', { timeout: 5000 }, async t => {
  const requests = [], sockets = new Map(), peers = []
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    requests.push([url, init.body])
    return url.endsWith('/v1/ice-config')
      ? Response.json({ ice_servers: [{ urls: 'stun:ice.test' }] })
      : Response.json({ signal_token: url.includes('/one/') ? 'token-one' : 'token-two' })
  })
  // Run the actual SPAKE2 initialization, WS first frame and Jingle offer.
  // Only the browser's network and media endpoints are simulated.
  const bothReady = Promise.withResolvers()
  globalThis.WebSocket = class {
    static OPEN = 1
    readyState = 1
    constructor(url) {
      this.url = url
      queueMicrotask(() => this.onopen())
    }
    send(data) {
      const frame = JSON.parse(data)
      if (frame.type === 'auth') {
        this.auth = frame
        queueMicrotask(() => this.onmessage({ data: '{"type":"auth_ok"}' }))
      } else if (frame.payload.includes('session-initiate')) {
        this.peer = peers.find(pc => frame.payload.includes(pc.sdp))
        sockets.set(this.auth.device_id, this)
        if (sockets.size === 2) bothReady.resolve()
      }
    }
    close() { this.closed = true }
  }
  globalThis.RTCPeerConnection = class {
    constructor(config) { this.config = config; this.sdp = 'offer-' + peers.push(this) }
    addTransceiver() { return {} }
    async createOffer() { return { sdp: this.sdp } }
    async setLocalDescription() {}
    close() { this.closed = true }
  }
  const first = preview(t), second = preview(t, 'two', 'code-two')
  await bothReady.promise
  const a = sockets.get('one'), b = sockets.get('two')
  for (const [id, socket] of sockets) {
    assert.ok(requests.some(([url, body]) =>
      url === 'https://signal.test/v1/devices/' + id + '/access-code:verify'
      && JSON.parse(body).code === 'code-' + id))
    assert.equal(socket.url, 'wss://signal.test/v1/realtime/signal')
    assert.equal(socket.auth.signal_token, 'token-' + id)
    assert.equal(socket.auth.role, 'client')
    assert.deepEqual(socket.peer.config.iceServers, [{ urls: 'stun:ice.test' }])
  }
  assert.notEqual(a.auth.client_id, b.auth.client_id)
  assert.equal(localStorage.length, 1)
  const sent = []
  for (const label of ['control', 'event', 'file-transfer']) {
    a.peer.ondatachannel({ channel: {
      label, readyState: 'open', send: data => sent.push([label, decodeControlMessage(data)]),
    } })
  }
  assert.deepEqual(sent, [
    ['control', { capabilities: { capabilities: '' } }],
    ['control', { audioControl: { enable: false } }],
    ['control', { videoControl: { enable: true, targetFramerate: 5 } }],
  ])
  const track = kind => Object.assign(new EventTarget(), { kind, stop() { this.stopped = true } })
  const audio = track('audio'), video = track('video')
  a.peer.ontrack({ track: audio })
  a.peer.ontrack({ track: video, streams: [new MediaStream([audio, video])] })
  assert.equal(audio.stopped, true)
  assert.deepEqual(first.streams[0].tracks, [video])
  assert.equal(second.streams.length, 0)
  first.stop()
  first.stop()
  assert.ok(video.stopped && a.closed && a.peer.closed)
  assert.deepEqual(first.errors, [])
  assert.ok(!b.closed && !b.peer.closed)
  b.onmessage({ data: '{"type":"error","data":{"code":"HOST_OFFLINE"}}' })
  assert.deepEqual(second.errors, ['offline'])
  assert.ok(b.closed && b.peer.closed)
})

test('missing code, API and throttling failures are reported once without opening signaling', async t => {
  const responses = [
    ['INVALID_CODE', 403], ['TOO_MANY_ATTEMPTS', 403], ['RATE_LIMITED', 429],
    ['HOST_OFFLINE', 409], ['INTERNAL', 500],
  ]
  const fetch = t.mock.method(globalThis, 'fetch', async () => {
    const [code, status] = responses.shift()
    return Response.json({ code }, { status })
  })
  const attempts = [preview(t, 'one', ''), ...responses.map(() => preview(t))]
  await flush()
  assert.equal(fetch.mock.callCount(), 5)
  assert.deepEqual(attempts.map(p => p.errors), [
    ['auth'], ['auth'], ['limited'], ['limited'], ['offline'], ['failed'],
  ])
})

test('cancelling during verification or ICE aborts fetch and ignores late completion', async t => {
  const connect = t.mock.method(Session.prototype, 'connect', async () => {})
  let signal, pending
  t.mock.method(globalThis, 'fetch', async (url, init) => {
    if (pending.ice && !url.endsWith('/v1/ice-config')) return Response.json({ signal_token: 'token' })
    signal = init.signal
    return pending.promise
  })
  for (const ice of [false, true]) {
    pending = { ...Promise.withResolvers(), ice }
    const p = preview(t)
    await flush()
    assert.equal(signal.aborted, false)
    p.stop()
    assert.equal(signal.aborted, true)
    pending.resolve(Response.json({ signal_token: 'token', ice_servers: [] }))
    await flush()
    assert.deepEqual(p.errors, [])
  }
  assert.equal(connect.mock.callCount(), 0)
})

test('disconnect during Web Crypto never resurrects signaling', async t => {
  const connect = t.mock.method(WebSocketTransport.prototype, 'connect', async () => {})
  const session = new Session()
  const handshake = session.connect('one', 'code-one', 'token-one')
  session.disconnect()
  await handshake
  assert.equal(connect.mock.callCount(), 0)
  assert.equal(session.state, SessionState.CLOSED)
})

test('cancelling a pending WS handshake settles its promise and removes callbacks', async () => {
  globalThis.WebSocket = class { close() { this.closed = true } }
  const transport = new WebSocketTransport({ signalingUrl: 'wss://signal.test' })
  const connected = transport.connect({ deviceId: 'one', signalToken: 'token-one' })
  const socket = transport.ws
  transport.disconnect()
  await assert.rejects(connected, /Disconnected/)
  assert.ok(socket.closed && !socket.onmessage && !socket.onopen)
})

test('a missing video track times out, tears down and drops subsequent events', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  let session
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const p = preview(t)
  await flush()
  t.mock.timers.tick(20_000)
  assert.equal(session.state, SessionState.CLOSED)
  session.dispatchEvent(new CustomEvent('signalingDisconnected'))
  session.dispatchEvent(new CustomEvent('track', { detail: { track: { kind: 'video' } } }))
  assert.deepEqual(p.errors, ['timeout'])
  assert.deepEqual(p.streams, [])
})

test('a transient ICE loss can recover, while prolonged loss ends the preview exactly once', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  let session
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const p = preview(t)
  await flush()
  session.pc = { close() {}, iceConnectionState: 'disconnected' }
  const track = Object.assign(new EventTarget(), { kind: 'video', stop() { this.stopped = true } })
  session.dispatchEvent(new CustomEvent('track', { detail: { track } }))
  session.dispatchEvent(new Event('iceDisconnected'))
  session.pc.iceConnectionState = 'connected'
  t.mock.timers.tick(20_000)
  assert.deepEqual(p.errors, [])
  assert.equal(p.streams.length, 1)
  session.pc.iceConnectionState = 'disconnected'
  session.dispatchEvent(new Event('iceDisconnected'))
  t.mock.timers.tick(5_000)
  track.dispatchEvent(new Event('ended'))
  assert.equal(session.state, SessionState.CLOSED)
  assert.equal(track.stopped, true)
  assert.deepEqual(p.errors, ['timeout'])
})
