import assert from 'node:assert/strict'
import test from 'node:test'
import { setImmediate as flush } from 'node:timers/promises'
import { computed, effectScope, ref } from 'vue'
import { Session, SessionState } from '../js/protocol/session.js'
import { decodeControlMessage, encodeControlMessage } from '../js/protocol/protobuf-messages.js'

Object.defineProperty(globalThis, 'localStorage', {
  value: { getItem: key => key === 'quickdesk_signaling_url' ? 'wss://signal.test' : null },
})
globalThis.window = new EventTarget()
globalThis.MediaStream = class {
  constructor([track]) { this.track = track }
}
const { useWallSessions } = await import('../src/utils/useWallSessions.js')

function fixture(t, view, count = 12) {
  const ids = Array.from({ length: count }, (_, i) => String(i))
  const rows = ref(ids.map(id => ({ id, accessCode: 'saved-' + id, offline: false })))
  const members = ref(ids.slice())
  const scope = ref('server/user')
  const sessions = new Map()
  const owner = effectScope()
  const wall = owner.run(() => useWallSessions(
    computed(() => new Map(rows.value.map(row => [row.id, { ...row }]))),
    computed(() => members.value),
    computed(() => scope.value),
    view,
  ))
  t.after(() => owner.stop())
  t.mock.method(globalThis, 'fetch', async () => Response.json({ signal_token: 'token', ice_servers: [] }))
  t.mock.method(Session.prototype, 'connect', async function (id, code) {
    this.accessCode = code
    sessions.set(id, this)
  })
  function video(id) {
    const track = Object.assign(new EventTarget(), { kind: 'video', stop() { this.stopped = true } })
    sessions.get(id).dispatchEvent(new CustomEvent('track', { detail: { track } }))
    const source = wall.stream(id)
    assert.ok(source instanceof MediaStream)
    assert.equal(source.track, track)
    return source
  }
  return { wall, sessions, ids, rows, members, scope, owner, video }
}

test('four concurrent startups and cancellation of pending work above nine', async t => {
  const { wall, ids, sessions, video } = fixture(t)
  for (const id of ids) assert.equal(wall.start(id), true)
  await flush()
  assert.deepEqual([...sessions.keys()], ids.slice(0, 4))
  assert.equal(wall.state('4'), 'queued')
  assert.equal(wall.state('9'), 'queued')
  const source = video('0')
  assert.equal(wall.state('0'), 'waiting')
  assert.equal(wall.state('4'), 'queued')
  wall.firstFrame('0', source)
  assert.equal(wall.state('0'), 'live')
  assert.equal(wall.state('4'), 'connecting')
  assert.equal(wall.start('9'), true)
  wall.stop('6')
  wall.stop('1')
  assert.equal(wall.state('5'), 'connecting')
  wall.stop('2')
  assert.equal(wall.state('7'), 'connecting')
  assert.equal(wall.state('9'), 'queued')
  wall.stopAll()
  await flush()
  assert.equal(sessions.size, 4)
  assert.ok([...sessions.values()].every(session => session.state === SessionState.CLOSED))
  assert.ok(ids.every(id => wall.state(id) === 'idle'))
})

test('36 devices reach first frame in waves of four, without duplicate connections', async t => {
  const { wall, ids, sessions, video } = fixture(t, {}, 36)
  ids.forEach(id => wall.start(id))
  for (let i = 0; i < ids.length; i += 4) {
    await flush()
    assert.equal(sessions.size, i + 4)
    assert.equal(ids.filter(id => wall.state(id) === 'connecting').length, 4)
    for (const id of ids.slice(i, i + 4)) wall.firstFrame(id, video(id))
  }
  assert.equal(ids.filter(id => wall.state(id) === 'live').length, 36)
})

test('actual encoded packets pause synchronously on hide and resume with pixel bounds, rate and stream choice', async t => {
  globalThis.document = Object.assign(new EventTarget(), { hidden: false })
  globalThis.devicePixelRatio = 2
  t.after(() => { delete globalThis.document; delete globalThis.devicePixelRatio })
  const visibleIds = ref(['0'])
  const sizes = ref({ 0: { width: 251, height: 147 } })
  const { wall, sessions } = fixture(t, { visibleIds, sizes })
  wall.start('0')
  await flush()
  const sent = []
  const channel = Object.assign(new EventTarget(), { label: 'control', readyState: 'open', send: bytes => sent.push(bytes) })
  const session = sessions.get('0')
  session.dispatchEvent(new CustomEvent('datachannel', { detail: { channel } }))
  const track = Object.assign(new EventTarget(), { kind: 'video', stop() {} })
  session.dispatchEvent(new CustomEvent('track', { detail: { track, streams: [{ id: 'main' }] } }))
  wall.firstFrame('0', wall.stream('0'))
  await flush()
  const packets = () => sent.map(decodeControlMessage).filter(p => p.videoControl).map(p => p.videoControl)
  const resume = { enable: true, targetFramerate: 8, previewMaxWidth: 502, previewMaxHeight: 294, previewStreamId: 'main' }
  assert.deepEqual(packets().at(-1), resume)
  assert.ok(sent.some(data => Buffer.from(data).equals(Buffer.from(encodeControlMessage({
    peerConnectionParameters: { preferredMinBitrateBps: 0, preferredMaxBitrateBps: 20e6 },
  })))))
  visibleIds.value = []
  await flush()
  assert.deepEqual([...sent.at(-1)], [26, 2, 8, 0])
  visibleIds.value = ['0']
  await flush()
  assert.deepEqual(packets().at(-1), resume)
  document.hidden = true
  document.dispatchEvent(new Event('visibilitychange'))
  assert.deepEqual([...sent.at(-1)], [26, 2, 8, 0])
  assert.equal(wall.health('0'), 'paused')
  const before = sent.length
  wall.start('1')
  sizes.value = { 0: { width: 320, height: 180 } }
  await flush()
  assert.equal(sessions.size, 1)
  assert.equal(sent.length, before)
  document.hidden = false
  document.dispatchEvent(new Event('visibilitychange'))
  assert.deepEqual(packets().at(-1), { ...resume, targetFramerate: 10, previewMaxWidth: 640, previewMaxHeight: 360 })
  await flush()
  assert.equal(sessions.size, 2)
  window.dispatchEvent(Object.assign(new Event('pagehide'), { persisted: true }))
  assert.deepEqual(packets().at(-1), { enable: false })
  window.dispatchEvent(new Event('pageshow'))
  assert.equal(packets().at(-1).enable, true)
})

test('an old video element cannot complete or fail a replacement preview', async t => {
  const { wall, video } = fixture(t)
  wall.start('0')
  await flush()
  const old = video('0')
  wall.stop('0')
  assert.equal(old.track.stopped, true)
  assert.equal(wall.stream('0'), null)
  wall.start('0')
  await flush()
  const current = video('0')
  wall.firstFrame('0', old)
  wall.mediaError('0', old)
  assert.equal(wall.state('0'), 'waiting')
  wall.firstFrame('0', current)
  assert.equal(wall.state('0'), 'live')
  wall.mediaError('0', current)
  assert.equal(wall.state('0'), 'failed')
  assert.equal(wall.stream('0'), null)
  assert.equal(current.track.stopped, true)
})

test('first frame timeout frees a startup slot without cancelling a live neighbor', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const { wall, video, ids } = fixture(t)
  for (const id of ids.slice(0, 6)) wall.start(id)
  await flush()
  const pending = video('0')
  wall.firstFrame('1', video('1'))
  t.mock.timers.tick(14_999)
  assert.equal(wall.state('0'), 'waiting')
  assert.equal(wall.state('5'), 'queued')
  t.mock.timers.tick(1)
  assert.equal(wall.state('0'), 'timeout')
  assert.equal(pending.track.stopped, true)
  assert.equal(wall.state('1'), 'live')
  assert.equal(wall.state('5'), 'connecting')
})

test('unavailable, offline and missing credentials never trigger batch verification', async t => {
  const { rows, sessions, wall, members } = fixture(t)
  rows.value[1].offline = true
  rows.value[2].accessCode = ''
  members.value.push('missing')
  for (const id of ['missing', '1', '2']) wall.start(id)
  assert.equal(wall.state('missing'), 'unavailable')
  assert.equal(wall.state('1'), 'offline')
  assert.equal(wall.state('2'), 'auth')
  await flush()
  assert.equal(sessions.size, 0)
  wall.start('2', 'temporary')
  await flush()
  assert.equal(sessions.get('2').accessCode, 'temporary')
  assert.equal(rows.value[2].accessCode, '')
  wall.stop('2')
  assert.equal(wall.state('2'), 'auth')
})

test('auth and rate-limit failures release capacity without automatic retries', async t => {
  const { wall, ids, sessions, rows } = fixture(t)
  for (const id of ids.slice(0, 6)) wall.start(id)
  await flush()
  for (const [id, reason] of [['0', 'AUTH_INVALID'], ['1', 'RATE_LIMITED']]) {
    sessions.get(id).dispatchEvent(new CustomEvent('stateChange', {
      detail: { newState: SessionState.FAILED, reason },
    }))
  }
  await flush()
  assert.equal(wall.state('0'), 'auth')
  assert.equal(wall.state('1'), 'limited')
  assert.ok(sessions.has('4') && sessions.has('5'))
  wall.start('0')
  assert.equal(wall.state('0'), 'auth')
  rows.value[0].accessCode = 'new-code'
  assert.equal(wall.state('0'), 'idle')
  assert.equal(wall.state('1'), 'limited')
})

test('membership, catalog access, account, pagehide and unmount each clean up sessions', async t => {
  const { rows, sessions, wall, members, scope, owner, ids } = fixture(t)
  for (const id of ids.slice(0, 6)) wall.start(id)
  await flush()
  members.value = members.value.filter(id => id !== '0' && id !== '4')
  assert.equal(sessions.get('0').state, SessionState.CLOSED)
  assert.equal(wall.state('5'), 'connecting')
  rows.value = rows.value.filter(row => row.id !== '1')
  assert.equal(sessions.get('1').state, SessionState.CLOSED)
  assert.equal(wall.state('1'), 'unavailable')
  scope.value = 'another-user'
  await flush()
  assert.ok([...sessions.values()].every(session => session.state === SessionState.CLOSED))
  assert.equal(sessions.has('4'), false)
  assert.equal(sessions.has('5'), false)
  wall.start('7')
  await flush()
  window.dispatchEvent(new Event('pagehide'))
  assert.equal(sessions.get('7').state, SessionState.CLOSED)
  wall.start('8')
  await flush()
  owner.stop()
  assert.equal(sessions.get('8').state, SessionState.CLOSED)
})

test('stop selected cancels queued targets before draining the remaining queue', async t => {
  const { wall, ids, sessions } = fixture(t)
  for (const id of ids.slice(0, 6)) wall.start(id)
  await flush()
  wall.stopMany(['0', '4'])
  await flush()
  assert.equal(wall.state('0'), 'idle')
  assert.equal(sessions.has('4'), false)
  assert.equal(wall.state('5'), 'connecting')
  assert.equal(wall.state('1'), 'connecting')
})
