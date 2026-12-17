import { test } from 'node:test'
import assert from 'node:assert/strict'
import { remotePreferences } from '../js/storage/remote-preferences.js'
test('safe media choices follow the device without granting access on reconnect', () => {
  const map = new Map()
  const store = { getItem: k => map.get(k), setItem: (k,v) => map.set(k,v) }
  const prefs = id => remotePreferences('wss://test.invalid', id, store)
  prefs('A').save('audio', false)
  prefs('A').save('framerate', 60)
  prefs('A').save('role', 'control')
  prefs('A').save('bitrate', 999)
  assert.deepEqual(prefs('A').read(), { audio: false, framerate: 60 })
  assert.deepEqual(prefs('B').read(), {})
  prefs('A').save('bitrate', 5 * 1048576)
  assert.equal(prefs('A').read().bitrate, 5 * 1048576)
  prefs('A').save('bitrate', 0)
  assert.equal(prefs('A').read().bitrate, 0)
  assert.deepEqual(prefs('B').read(), {})
  map.set('quickdesk_user_info', '{"id":2}')
  assert.deepEqual(prefs('A').read(), {})
})
