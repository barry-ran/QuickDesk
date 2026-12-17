import assert from 'node:assert/strict'
import test from 'node:test'
import { IceConfigFetcher } from '../js/ice-config-fetcher.js'
import { Session } from '../js/protocol/session.js'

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
