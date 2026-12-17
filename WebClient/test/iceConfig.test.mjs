import assert from 'node:assert/strict'
import test from 'node:test'
import { IceConfigFetcher } from '../js/ice-config-fetcher.js'
import { Session, SessionState } from '../js/protocol/session.js'
import { readIceTransportPolicy, saveIceTransportPolicy } from '../js/storage/ice-policy.js'

const fetcher = new IceConfigFetcher('wss://fixture-signal.invalid')
const auth = { username: 'fixture-user', credential: 'fixture-key' }

test('a damaged ICE entry does not drop valid UDP, TCP, TLS or IPv6 alternatives', async t => {
  t.mock.method(globalThis, 'fetch', async () => Response.json({
    ice_servers: [
      null, { urls: 42 }, { urls: [] },
      { urls: 'stun:stun.invalid' },
      { ...auth, urls: [
        'turn:192.0.2.1:3478?transport=udp', null, {}, 'turn:host:0',
        'turn:[2001:db8::1]?transport=tcp', 'turn:[1:2:3]', 'turn:host:65536',
        'turns:host?transport=udp', 'turn:host?transport=quic', 'turn:bad@host',
        'turn:host?transport=udp?transport=tcp', 'turn:999.2.3.4', 'https://bad.invalid',
        'TURNS:relay.invalid:443?TRANSPORT=TCP',
      ] },
      { ...auth, urls: 'turns:backup.invalid' },
    ],
  }))
  assert.deepEqual(await fetcher.getIceServers(), [
    { urls: 'stun:stun.invalid' },
    { ...auth, urls: ['turn:192.0.2.1:3478?transport=udp',
      'turn:[2001:db8::1]?transport=tcp', 'turns:relay.invalid:443?transport=tcp'] },
    { ...auth, urls: 'turns:backup.invalid' },
  ])
})

test('legacy ICE responses keep STUN but omit unusable TURN credentials', async t => {
  t.mock.method(globalThis, 'fetch', async () => Response.json({
    iceServers: [
      { urls: ['turn:relay.invalid', 'stun:[::1]'] },
      { ...auth, urls: 'turn:relay.invalid', username: '码'.repeat(170) },
      { ...auth, urls: 'turn:relay.invalid', credential: 123 },
      { ...auth, urls: 'turn:relay.invalid', credential: ' ' },
      { urls: 'stun:host?transport=tcp' },
      { ...auth, urls: 'turn:relay.invalid' },
    ],
  }))
  assert.deepEqual(await fetcher.getIceServers(), [
    { urls: ['stun:[::1]'] }, { ...auth, urls: 'turn:relay.invalid' },
  ])
})

test('ICE fetch diagnostics exclude server URLs and exception data', async t => {
  const logs = []
  for (const level of ['log', 'warn']) {
    t.mock.method(console, level, (...args) => logs.push(args.join(' ')))
  }
  const fetch = t.mock.method(globalThis, 'fetch', async () => { throw new Error('fixture-error') })
  assert.deepEqual(await fetcher.getIceServers(), [])
  fetch.mock.mockImplementation(async () => new Response('fixture-response', { status: 503 }))
  assert.deepEqual(await fetcher.getIceServers(), [])
  assert.match(logs.join(' '), /503/)
  assert.doesNotMatch(logs.join(' '), /fixture-/)
})

test('peer creation and ICE errors never expose rejected URLs or candidate text', async t => {
  const original = globalThis.RTCPeerConnection
  t.after(() => {
    if (original) globalThis.RTCPeerConnection = original
    else delete globalThis.RTCPeerConnection
  })
  const logs = []
  const session = new Session()
  session._log = message => logs.push(message)
  globalThis.RTCPeerConnection = class {
    constructor() { throw new Error('turn:fixture-host.invalid') }
  }
  assert.throws(() => session._createPeerConnection(), { message: 'RTCPeerConnection creation failed' })
  globalThis.RTCPeerConnection = class {
    async addIceCandidate() { throw new Error('fixture-error') }
  }
  session._createPeerConnection()
  session.pc.onicecandidateerror({ errorCode: 701, url: 'turn:fixture-host.invalid', errorText: 'fixture-error' })
  session._pendingIceCandidates.push({ candidate: 'fixture-candidate' })
  await session._processPendingCandidates()
  assert.match(logs.join(' '), /701/)
  assert.doesNotMatch(logs.join(' '), /fixture-/)
})

function mockPeerConnection(t) {
  const original = globalThis.RTCPeerConnection
  t.after(() => {
    if (original) globalThis.RTCPeerConnection = original
    else delete globalThis.RTCPeerConnection
  })
  globalThis.RTCPeerConnection = class {
    constructor(config) { this.config = config }
    getConfiguration() { return this.config }
    getStats() { return Promise.resolve(new Map()) }
    close() { this.connectionState = 'closed' }
  }
}

function peerSession(t, options = {}) {
  mockPeerConnection(t)
  const session = new Session(options)
  session._log = () => {}
  session._createPeerConnection()
  return session
}

test('relay-only persists for new cloud sessions and keeps all valid TURN alternatives', t => {
  const store = new Map()
  const storage = { getItem: key => store.get(key), setItem: (key, value) => store.set(key, value) }
  assert.equal(readIceTransportPolicy(storage), 'all')
  saveIceTransportPolicy('relay', storage)
  const iceTransportPolicy = readIceTransportPolicy(storage)
  const urls = ['turn:udp.test', 'turn:tcp.test?transport=tcp', 'turns:tls.test']
  const iceServers = [{ urls: 'stun:discovery.test' }, { ...auth, urls: ['stun:mixed.test', ...urls] }]
  const session = peerSession(t, { iceServers, iceTransportPolicy })
  assert.equal(session.pc.config.iceTransportPolicy, 'relay')
  assert.deepEqual(session.pc.config.iceServers, [{ ...auth, urls }])
  saveIceTransportPolicy('all', storage)
  assert.equal(readIceTransportPolicy(storage), 'all')
  assert.equal(session.pc.config.iceTransportPolicy, 'relay')
  session.pc.iceConnectionState = 'failed'
  session.pc.oniceconnectionstatechange()
  assert.equal(session.failureReason, 'TURN_UNAVAILABLE')
})

test('relay-only rejects absent, unusable or unauthenticated TURN before signaling', () => {
  for (const iceServers of [[], [{ urls: 'stun:only.test' }], [{ urls: 'turn:missing.test' }],
    [{ ...auth, urls: 'turns:invalid.test?transport=udp' }]]) {
    assert.throws(() => new Session({ iceServers, iceTransportPolicy: 'relay' }), /TURN_UNAVAILABLE/)
  }
})

test('a browser ignoring the relay policy is closed before it can negotiate', t => {
  mockPeerConnection(t)
  const session = new Session({
    iceTransportPolicy: 'relay', iceServers: [{ ...auth, urls: 'turns:relay.test' }],
  })
  const close = t.mock.method(globalThis.RTCPeerConnection.prototype, 'close')
  t.mock.method(globalThis.RTCPeerConnection.prototype, 'getConfiguration',
    () => ({ iceTransportPolicy: 'all' }))
  assert.throws(() => session._createPeerConnection(), { message: 'TURN_UNAVAILABLE' })
  assert.equal(close.mock.callCount(), 1)
  assert.equal(session.pc, null)
})

test('automatic sessions keep STUN and LAN bypasses the cloud relay policy', t => {
  const iceServers = [{ urls: 'stun:only.test' }]
  const session = peerSession(t, { iceServers })
  assert.deepEqual(session.pc.config.iceServers, iceServers)
  assert.notEqual(session.pc.config.iceTransportPolicy, 'relay')
  const lan = new Session({ lanClientId: 'local', iceTransportPolicy: 'relay', iceServers })
  lan._log = () => {}
  lan._createPeerConnection()
  assert.deepEqual(lan.pc.config.iceServers, [])
  assert.notEqual(lan.pc.config.iceTransportPolicy, 'relay')
})

test('ICE failure is reported once even when statistics never finish', t => {
  const session = peerSession(t)
  const peer = session.pc
  const states = []
  session.addEventListener('stateChange', ({ detail }) => states.push(detail.newState))
  peer.getStats = () => new Promise(() => {})
  peer.iceConnectionState = 'failed'
  peer.oniceconnectionstatechange()
  peer.connectionState = 'failed'
  peer.onconnectionstatechange()
  assert.deepEqual(states, [SessionState.FAILED])
})

test('late ICE statistics cannot override a recovered connection', async t => {
  const session = peerSession(t)
  const peer = session.pc
  const pending = Promise.withResolvers()
  peer.getStats = () => pending.promise
  peer.iceConnectionState = 'failed'
  peer.oniceconnectionstatechange()
  peer.iceConnectionState = 'connected'
  peer.oniceconnectionstatechange()
  pending.resolve(new Map())
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(session.state, SessionState.CONNECTED)
})

test('late peer failures cannot revive a closed LAN session', async t => {
  const session = peerSession(t, { lanClientId: 'local', iceServers: [{ urls: 'stun:ignored.test' }] })
  const peer = session.pc
  assert.deepEqual(peer.config.iceServers, [])
  const pending = Promise.withResolvers()
  peer.getStats = () => pending.promise
  peer.connectionState = 'failed'
  peer.onconnectionstatechange()
  session.disconnect()
  pending.reject(new Error('peer closed'))
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(session.state, SessionState.CLOSED)
  assert.doesNotThrow(() => peer.oniceconnectionstatechange())
  assert.doesNotThrow(() => peer.onconnectionstatechange())
})
