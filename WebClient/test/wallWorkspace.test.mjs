import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  wallKey, readWall, saveWall, addToWall, swapSlots, removeSlot,
} from '../src/utils/wallWorkspace.js'

const key = wallKey('wss://example.org', 42)
const empty = { gridSize: 4, active: 0, groups: [{ name: '', slots: [] }] }

function installStorage(t, storage = new Map()) {
  const original = Object.getOwnPropertyDescriptor(globalThis, 'localStorage')
  Object.defineProperty(globalThis, 'localStorage', {
    configurable: true,
    value: {
      getItem: key => storage.get(key) ?? null,
      setItem: (key, value) => storage.set(key, value),
    },
  })
  t.after(() => {
    if (original) Object.defineProperty(globalThis, 'localStorage', original)
    else delete globalThis.localStorage
  })
  return storage
}

test('storage scope requires a server and an account, without URL secrets', t => {
  const data = installStorage(t)
  assert.ok(key)
  assert.equal(wallKey('wss://EXAMPLE.org:443/', '42'), key)
  for (const id of [0, '0', ' ', undefined, null, {}, false]) {
    assert.equal(wallKey('wss://example.org', id), '')
  }
  for (const url of ['', 'invalid', 'file:///tmp', 'wss://u:p@example.org', 'wss://example.org/?token=x']) {
    assert.equal(wallKey(url, 42), '')
  }
  assert.equal(saveWall('', empty), false)
  assert.equal(saveWall('quickdesk_user_info', empty), false)
  assert.equal(data.size, 0)
  assert.ok(saveWall(key, { ...empty, gridSize: 6 }))
  for (const other of [wallKey('wss://example.org', 43), wallKey('wss://example.net', 42),
    wallKey('wss://example.org/tenant', 42)]) {
    assert.ok(other)
    assert.deepEqual(readWall(other), empty)
  }
  assert.equal(readWall(key).gridSize, 6)
})

test('storage allowlists layout fields and string IDs on both write and read', t => {
  const data = installStorage(t)
  const secret = { device_id: 'X', access_code: 'secret', signal_token: 'token', password: 'pw' }
  const input = {
    gridSize: 9, active: 1, ...secret,
    groups: [
      { name: 'ignored', slots: ['A', secret, ' A ', 'B', null], ...secret },
      { name: ' Lab ', slots: ['A', '', 'C', '', ''], ...secret },
    ],
  }
  const expected = {
    gridSize: 9, active: 1,
    groups: [{ name: '', slots: ['A', '', '', 'B'] }, { name: 'Lab', slots: ['A', '', 'C'] }],
  }
  assert.ok(saveWall(key, input))
  assert.deepEqual(JSON.parse(data.get(key)), expected)
  data.set(key, JSON.stringify(input))
  assert.deepEqual(readWall(key), expected)
})

test('missing, malformed, or unavailable storage gives independent defaults', t => {
  const data = installStorage(t)
  readWall(key).groups[0].slots.push('temporary')
  for (const value of [null, '{', '[]', '{"gridSize": 11, "active": -1, "groups": [null]}']) {
    data.set(key, value)
    assert.deepEqual(readWall(key), empty)
  }
  data.get = data.set = () => { throw new Error('unavailable') }
  assert.deepEqual(readWall(key), empty)
  assert.equal(saveWall(key, empty), false)
})

test('fresh walls auto fit, legacy walls retain fixed slots and each group persists only safe preferences', t => {
  const data = installStorage(t)
  assert.equal(readWall(key, true).groups[0].layout.mode, 'auto')
  data.set(key, JSON.stringify({ gridSize: 6, active: 1, groups: [
    { name: '', slots: ['A'] },
    { name: 'Lab', slots: ['B'], layout: { mode: 'custom', columns: 5, rows: 2, split: 62, seconds: 20,
      widths: [0.25, 0.75], heights: [0, 'secret'], pins: ['B', 'missing', 'B'], locked: true, accessCode: 'secret' } },
  ] }))
  const loaded = readWall(key, true)
  assert.equal(loaded.groups[0].layout.mode, 'fixed')
  assert.equal(loaded.groups[0].layout.grid, 6)
  const prefs = loaded.groups[1].layout
  assert.equal(prefs.mode, 'custom')
  assert.equal(prefs.seconds, 20)
  assert.equal(prefs.locked, true)
  assert.deepEqual(prefs.widths, [0.25, 0.75])
  assert.deepEqual(prefs.heights, [])
  assert.deepEqual(prefs.pins, ['B'])
  prefs.signalToken = 'secret'
  assert.ok(saveWall(key, loaded))
  assert.doesNotMatch(data.get(key), /secret|signalToken|accessCode/)
  assert.equal(readWall(key, true).groups[1].layout.split, 62)
})

test('corrupt groups cannot change the active target by shifting group indexes', t => {
  const data = installStorage(t)
  const groups = [{}, { name: 'Lab' }, null, { name: 'lab ' }, { name: 'office', slots: ['B'] }]
  data.set(key, JSON.stringify({ active: 4, groups }))
  assert.deepEqual(readWall(key), {
    gridSize: 4, active: 2,
    groups: [{ name: '', slots: [] }, { name: 'Lab', slots: [] }, { name: 'office', slots: ['B'] }],
  })
  data.set(key, JSON.stringify({ active: 2, groups }))
  assert.equal(readWall(key).active, 0)
  const many = Array.from({ length: 25 }, (_, i) => ({ name: String(i).padEnd(40, 'X') }))
  assert.ok(saveWall(key, { active: 24, groups: many }))
  const stored = readWall(key)
  assert.equal(stored.groups.length, 24)
  assert.equal(stored.groups[1].name.length, 32)
  assert.equal(stored.active, 0)
})

test('batch add prioritizes an empty absolute target, then this page, then append', () => {
  const slots = Object.freeze(['A', '', 'B', '', 'C', '', 'D', '', 'E', '', 'F'])
  const ids = Object.freeze(['A', '', 'G', 'G', 'H', 'I', 'J'])
  assert.deepEqual(addToWall(slots, ids, 4, 1, 7), {
    slots: ['A', '', 'B', '', 'C', 'H', 'D', 'G', 'E', '', 'F', 'I', 'J'], first: 7,
  })
  for (const target of [1, 4, 12, 2.5]) {
    assert.equal(addToWall(slots, ids, 4, 1, target).first, 5)
  }
  assert.deepEqual(addToWall(slots, ['C', 'F', null], 4, 1), { slots, first: -1 })
  assert.deepEqual(addToWall([], ['X', 'Y'], 6, 0, 5), {
    slots: ['Y', '', '', '', '', 'X'], first: 5,
  })
})

test('moving and removing tiles preserves holes and trims only the trailing empties', () => {
  const slots = Object.freeze(['A', '', 'B', 'C'])
  assert.deepEqual(swapSlots(slots, 0, 2), ['B', '', 'A', 'C'])
  assert.deepEqual(swapSlots(slots, 3, 1), ['A', 'C', 'B'])
  assert.deepEqual(swapSlots(['A'], 0, 8), ['', '', '', '', '', '', '', '', 'A'])
  assert.deepEqual(swapSlots(['A', 'B'], 0, 9), ['A', 'B'])
  assert.deepEqual(removeSlot(slots, 0), ['', '', 'B', 'C'])
  assert.deepEqual(removeSlot(['A', '', 'B'], 2), ['A'])
  assert.deepEqual(removeSlot(['A'], 0), [])
  for (const result of [swapSlots(slots, 1, 3), swapSlots(slots, 0, -1),
    swapSlots(slots, 0, 1e9), removeSlot(slots, -1)]) {
    assert.deepEqual(result, slots)
    assert.notEqual(result, slots)
  }
})
