import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate as flush } from 'node:timers/promises'
import { JSDOM } from 'jsdom'
import { decodeControlMessage, decodeEventMessage, encodeControlMessage } from '../js/protocol/protobuf-messages.js'
import { Session, SessionState } from '../js/protocol/session.js'
import { saveIceTransportPolicy } from '../js/storage/ice-policy.js'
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
    ['control', { capabilities: { capabilities: 'qd-wall-preview qd-wall-ack qd-session-role qd-role-preview' } }],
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

test('wall previews honor the relay policy and surface missing TURN before signaling', async t => {
  const original = globalThis.RTCPeerConnection
  saveIceTransportPolicy('relay')
  t.after(() => {
    localStorage.removeItem('quickdesk_ice_transport_policy')
    if (original) globalThis.RTCPeerConnection = original
    else delete globalThis.RTCPeerConnection
  })
  let servers = [{ urls: 'stun:only.test' }]
  t.mock.method(globalThis, 'fetch', async url => Response.json(
    url.endsWith('/v1/ice-config') ? { ice_servers: servers } : { signal_token: 'fixture' }))
  const sessions = []
  globalThis.RTCPeerConnection = class {
    constructor(config) { this.config = config }
    getConfiguration() { return this.config }
    close() {}
  }
  t.mock.method(Session.prototype, 'connect', async function () {
    this._createPeerConnection()
    sessions.push(this)
  })
  const unavailable = preview(t)
  await flush()
  assert.deepEqual(unavailable.errors, ['relayUnavailable'])
  assert.equal(sessions.length, 0)
  servers = [{ urls: 'turns:relay.test', username: 'fixture', credential: 'test' }]
  const active = preview(t)
  await flush()
  assert.deepEqual(active.errors, [])
  assert.equal(sessions[0].pc.config.iceTransportPolicy, 'relay')
  assert.deepEqual(sessions[0].pc.config.iceServers, servers)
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

test('账号预览票据在信令握手时被拒，提示账号授权失败而不索要设备码', async t => {
  const { userApi } = await import('../src/api/userApi.js')
  const calls = []
  t.mock.method(userApi, 'getUserInfo', () => ({ id:7 }))
  t.mock.method(userApi, 'getToken', () => 'test-only')
  t.mock.method(userApi, 'matchesServer', () => true)
  t.mock.method(globalThis, 'fetch', async url => {
    calls.push(new URL(url).pathname)
    if (url.endsWith('/capabilities')) return Response.json({version:2, online:true, host_supported:true})
    if (url.endsWith('/access/connect')) return Response.json({
      invite_role:'control', signal_token:'ticket', session_code:'QDI1-' + '1'.repeat(26),
    })
    return Response.json({ice_servers:[]})
  })
  const errors = []
  t.mock.method(Session.prototype, 'connect', async function () {
    this.dispatchEvent(new CustomEvent('stateChange', {detail:{newState:SessionState.FAILED, reason:'TOKEN_INVALID'}}))
  })
  t.after(startWallPreview({ deviceId:'123456789', account:true, onError:reason => errors.push(reason) }))
  await flush()
  assert.deepEqual(errors, ['accountError'])
  assert.deepEqual(calls, ['/v1/devices/123456789/access/capabilities',
    '/v1/me/devices/123456789/access/connect', '/v1/ice-config'])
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

test('only a verified display exposes input, and a new layout revokes the old endpoint', async t => {
  let session, endpoint, current, cursor
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const stop = startWallPreview({
    deviceId: 'screen', accessCode: 'code',
    onEndpoint(value) { endpoint = value },
    onCursor(value) { cursor = value },
    onStream(stream) { current = stream },
    onError: assert.fail,
  })
  t.after(stop)
  await flush()
  function channel(label) {
    const sent = []
    const ch = Object.assign(new EventTarget(), { label, readyState: 'open', sent, send(data) { sent.push(data) } })
    session.dispatchEvent(new CustomEvent('datachannel', { detail: { channel: ch } }))
    return ch
  }
  const control = channel('control')
  const events = channel('event')
  const track = Object.assign(new EventTarget(), { kind: 'video', stop() {} })
  session.dispatchEvent(new CustomEvent('track', { detail: { track, streams: [{ id: 'A' }] } }))
  assert.equal(endpoint, null)
  // ControlMessage.video_layout -> video_track { media_stream_id, width, height }.
  function report(id, width) {
    const data = Uint8Array.of(82, 9, 10, 7, 10, 1, id.charCodeAt(0), 32, width, 40, 90)
    control.dispatchEvent(new MessageEvent('message', { data: data.buffer }))
  }
  report('B', 120)
  assert.equal(endpoint, null)
  report('A', 120)
  assert.equal(endpoint.stream, current)
  assert.equal(endpoint.width, 120)
  assert.equal(endpoint.height, 90)
  const reviewed = endpoint
  report('A', 120)
  assert.equal(reviewed, endpoint)
  assert.equal(events.sent.length, 0)
  stop.setQuality({ enable: true, fps: 12, bps: 1500000 })
  assert.equal(decodeControlMessage(control.sent.at(-2)).videoControl.targetFramerate, 12)
  assert.deepEqual(control.sent.at(-1), encodeControlMessage({ peerConnectionParameters: { preferredMinBitrateBps: 0, preferredMaxBitrateBps: 1500000 } }))
  stop.setQuality({ enable: false, fps: 1, bps: 0 })
  assert.deepEqual([...control.sent.at(-1)], [26, 2, 8, 0])
  stop.setQuality({ enable: true, fps: 12, bps: 0 })
  assert.deepEqual(control.sent.at(-1), encodeControlMessage({ peerConnectionParameters: { preferredMinBitrateBps: 0, preferredMaxBitrateBps: 100000000 } }))
  const down = { keyEvent: { pressed: true, usbKeycode: 4 } }
  assert.equal(reviewed.send(down), false)
  control.dispatchEvent(new MessageEvent('message', { data: encodeControlMessage({ capabilities: { capabilities: 'legacy' } }).buffer }))
  assert.equal(await stop.requestRole('control'), true)
  const pointer = { width: 1, height: 1, data: Uint8Array.of(1, 2, 3, 255) }
  control.dispatchEvent(new MessageEvent('message', { data: encodeControlMessage({ cursorShape: pointer }).buffer }))
  assert.equal(cursor?.width, 1)
  assert.equal(reviewed.send(down), true)
  assert.equal(decodeEventMessage(events.sent[0]).keyEvent.pressed, true)
  report('A', 100)
  assert.notEqual(reviewed, endpoint)
  assert.equal(reviewed.send(down), false)
  assert.equal(reviewed.send({ keyEvent: { pressed: false, usbKeycode: 4 } }), true)
  stop()
  assert.equal(endpoint, null)
  assert.equal(reviewed.send(down), false)
})

test('monitor changes revoke old inputs, preserve both tracks, and keep host coordinates independent of encoder bounds', async t => {
  let session, endpoint, screens, selected
  const frames = [], sent = []
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const stop = startWallPreview({
    deviceId: 'dual', accessCode: 'fixture',
    onEndpoint(value) { endpoint = value },
    onDisplays(items, id) { screens = items; selected = id },
    onStream(value) { frames.push(value) },
    onError: assert.fail,
  })
  t.after(stop)
  await flush()
  const control = Object.assign(new EventTarget(), {
    label: 'control', readyState: 'open', send: bytes => sent.push(decodeControlMessage(bytes)),
  })
  const events = Object.assign(new EventTarget(), { label: 'event', readyState: 'open', send() {} })
  for (const channel of [control, events]) session.dispatchEvent(new CustomEvent('datachannel', { detail: { channel } }))
  const a = Object.assign(new EventTarget(), { kind: 'video', id: 'first', stop() { this.stopped = true } })
  const b = Object.assign(new EventTarget(), { kind: 'video', id: 'second', stop() { this.stopped = true } })
  for (const [id, track] of [['A', a], ['B', b]]) session.dispatchEvent(new CustomEvent('track', {
    detail: { track, streams: [{ id }] },
  }))
  assert.equal(endpoint, null, 'the track list alone does not authorize input')
  // Layout reports the original display geometry, not the decoded thumbnail.
  const layout = Uint8Array.of(82, 20, 10, 7, 10, 1, 65, 32, 120, 40, 90, 10, 9, 10, 1, 66, 16, 120, 32, 105, 40, 75)
  control.dispatchEvent(new MessageEvent('message', { data: layout.buffer }))
  assert.equal(screens.length, 2)
  const original = endpoint
  assert.equal(original.stream.tracks[0], a)
  stop.setQuality({ enable: true, fps: 8, width: 80, height: 64, bps: 0 })
  assert.equal(stop.selectDisplay('B'), true)
  assert.equal(selected, 'B')
  assert.equal(frames.at(-2), null)
  assert.equal(frames.at(-1).tracks[0], b)
  assert.equal(endpoint.originX, 120)
  assert.equal(endpoint.width, 105)
  assert.equal(endpoint.height, 75)
  assert.equal(original.send({ keyEvent: { pressed: true, usbKeycode: 4 } }), false)
  assert.equal(sent.some(p => p.clientResolution), false)
  assert.deepEqual(sent.at(-1).videoControl, {
    enable: true, targetFramerate: 8, previewMaxWidth: 80, previewMaxHeight: 64, previewStreamId: 'B',
  })
  assert.equal(stop.selectDisplay('missing'), false)
  assert.equal(stop.selectDisplay('A'), true)
  assert.equal(frames.at(-1).tracks[0], a)
  assert.notEqual(endpoint, original)
  assert.ok(!a.stopped && !b.stopped)
  stop()
  assert.ok(a.stopped && b.stopped)
  assert.deepEqual(sent.at(-1).videoControl, { enable: true, previewMaxWidth: 0, previewMaxHeight: 0, previewStreamId: '' })
  assert.deepEqual([...encodeControlMessage({ videoControl: {
    enable: true, previewMaxWidth: 80, previewMaxHeight: 64, previewStreamId: 'B',
  } })], [26, 9, 8, 1, 48, 80, 56, 64, 66, 1, 66])
})

test('heartbeats require host support, reject unsolicited or stale pongs and stop during pause', async t => {
  t.mock.timers.enable({ apis: ['setInterval', 'Date'], now: 2000 })
  let session
  const pings = [], activity = []
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const stop = startWallPreview({
    deviceId: 'heartbeat', accessCode: 'fixture', onStream() {}, onError: assert.fail,
    onHeartbeat(type, rtt) { activity.push([type, rtt]) },
  })
  t.after(stop)
  await flush()
  const control = Object.assign(new EventTarget(), {
    label: 'control', readyState: 'open',
    send(bytes) {
      const packet = decodeControlMessage(bytes).extensionMessage
      if (packet?.type === 'qd-wall-ping') pings.push(packet.data)
    },
  })
  const reply = message => control.dispatchEvent(new MessageEvent('message', { data: encodeControlMessage(message).buffer }))
  const pong = data => reply({ extensionMessage: { type: 'qd-wall-pong', data } })
  session.dispatchEvent(new CustomEvent('datachannel', { detail: { channel: control } }))
  reply({ capabilities: { capabilities: 'legacy' } })
  t.mock.timers.tick(3100)
  assert.deepEqual(pings, [])
  reply({ capabilities: { capabilities: 'legacy qd-wall-preview' } })
  t.mock.timers.tick(75)
  pong('unexpected')
  pong('1')
  pong('1')
  t.mock.timers.tick(2925)
  assert.deepEqual(pings, ['1', '2'])
  assert.deepEqual(activity, [['begin', undefined], ['pong', 75]])
  stop.setQuality({ enable: false })
  t.mock.timers.tick(60_000)
  stop.setQuality({ enable: true, fps: 4 })
  pong('2')
  assert.deepEqual(pings, ['1', '2', '3'])
  assert.equal(activity.at(-1)[0], 'begin')
  stop()
  t.mock.timers.tick(60_000)
  assert.equal(pings.length, 3)
})

test('preview acknowledgements are ordered and only the latest request and resume can refresh', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let session
  const packets = [], receipts = []
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  t.mock.method(Session.prototype, 'connect', async function () { session = this })
  const stop = startWallPreview({ deviceId: 'sync', accessCode: 'fixture', onError: assert.fail,
    onStream() {}, onSync: value => receipts.push(value) })
  t.after(stop)
  await flush()
  const channel = Object.assign(new EventTarget(), { label: 'control', readyState: 'open',
    send(bytes) { packets.push(decodeControlMessage(bytes)) } })
  session.dispatchEvent(new CustomEvent('datachannel', { detail: { channel } }))
  const reply = message => channel.dispatchEvent(new MessageEvent('message', { data: encodeControlMessage(message).buffer }))
  assert.equal(stop.refresh(), false)
  reply({ capabilities: { capabilities: 'qd-wall-ack' } })
  stop.setQuality({ enable: false })
  stop.setQuality({ enable: true, fps: 8 })
  assert.deepEqual(packets.slice(-2).map(p => p.extensionMessage), [
    { type: 'qd-wall-sync', data: '3' }, { type: 'qd-wall-refresh', data: '3' }])
  reply({ extensionMessage: { type: 'qd-wall-ack', data: '2' } })
  t.mock.timers.tick(5001)
  assert.equal(receipts.at(-1), 'unconfirmed')
  stop.refresh()
  reply({ extensionMessage: { type: 'qd-wall-ack', data: '4' } })
  assert.equal(receipts.at(-1), 'confirmed')
})
