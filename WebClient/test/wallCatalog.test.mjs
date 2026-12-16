import assert from 'node:assert/strict'
import { getEventListeners } from 'node:events'
import { registerHooks } from 'node:module'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { computed, effectScope, ref } from 'vue'

// Node 24 does not resolve the extensionless import in the browser sync client.
const resolver = registerHooks({
  resolve(name, context, next) {
    return next(name === './userApi' ? './userApi.js' : name, context)
  },
})
const storage = Object.getOwnPropertyDescriptor(globalThis, 'localStorage')
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null } })
const { useWallCatalog } = await import('../src/utils/wallCatalog.js')
const { userApi } = await import('../src/api/userApi.js')
const { userSync } = await import('../src/api/userSync.js')
resolver.deregister()
if (storage) Object.defineProperty(globalThis, 'localStorage', storage)
else delete globalThis.localStorage

const result = (...items) => ({ ok: true, data: { items } })
const send = (type, detail) => userSync.dispatchEvent(new CustomEvent(type, { detail }))

function fixture(t, initial = 'A') {
  const requests = { devices: [], favorites: [] }
  for (const [name, queue] of [['fetchMyDevices', requests.devices], ['fetchFavorites', requests.favorites]]) {
    t.mock.method(userApi, name, () => {
      const request = Promise.withResolvers()
      queue.push(request)
      return request.promise
    })
  }
  const key = ref(initial)
  const view = effectScope()
  const state = view.run(() => useWallCatalog(computed(() => key.value)))
  t.after(() => view.stop())
  return { key, view, ...state, ...requests }
}

test('wall orders owned devices before favorites, preserves presence and only fills missing codes', async t => {
  const { catalog, loading, error, devices, favorites } = fixture(t)
  assert.equal(loading.value, true)
  devices[0].resolve(result(
    { device_id: 'D', online: false, device_name: 'old', remark: ' Lab ', os: 'linux' },
    { device_id: 'B', online: true, logged_in: true, device_name: 'Desk 10', access_code: 'current' },
    { device_id: 'A', online: true, logged_in: false, device_name: 'Desk 2' },
    null, {}, { device_id: ' ' },
  ))
  favorites[0].resolve(result(
    { device_id: 'E', device_name: 'Room 10' },
    { device_id: 'D', device_name: 'Saved', access_password: 'backup' },
    { device_id: 'B', access_password: 'old' },
    { device_id: 'C', device_name: 'Room 2', remark: 'ignored', access_password: 'saved' },
  ))
  await setImmediate()
  assert.equal(loading.value, false)
  assert.equal(error.value, false)
  assert.deepEqual([...catalog.value.keys()], ['A', 'B', 'D', 'C', 'E'])
  assert.equal(catalog.value.get('A').offline, true)
  assert.equal(catalog.value.get('B').accessCode, 'current')
  assert.deepEqual(catalog.value.get('D'), {
    id: 'D', name: 'Lab', accessCode: 'backup', remoteOs: 'linux', offline: true,
  })
  assert.deepEqual(catalog.value.get('C'), {
    id: 'C', name: 'Room 2', accessCode: 'saved', remoteOs: '', offline: false,
  })
})

test('a snapshot supersedes pending lists, and each incremental update supersedes only its own list', async t => {
  const { catalog, loading, error, devices, favorites, refresh } = fixture(t)
  send('snapshot', { devices: [{ device_id: 'A', online: true }], favorites: [] })
  assert.equal(loading.value, false)
  devices[0].resolve(result({ device_id: 'stale' }))
  favorites[0].reject(new Error('old error'))
  await setImmediate()
  assert.deepEqual([...catalog.value.keys()], ['A'])
  assert.equal(error.value, false)

  const done = refresh()
  send('devices-changed', { devices: [{ device_id: 'A', online: false }] })
  devices[1].resolve(result({ device_id: 'A', online: true }))
  favorites[1].resolve(result({ device_id: 'B' }))
  await done
  assert.equal(catalog.value.get('A').offline, true)
  assert.equal(catalog.value.get('B').name, 'B')
  send('favorites-changed', { favorites: [] })
  assert.deepEqual([...catalog.value.keys()], ['A'])
  assert.equal(devices.length, 2)
  assert.equal(favorites.length, 2)
})

test('changing scope clears credentials immediately and ignores previous responses, even A to B to A', async t => {
  const { key, catalog, loading, error, devices, favorites, refresh } = fixture(t, '')
  await refresh()
  assert.equal(devices.length, 0)
  key.value = 'A'
  send('devices-changed', { devices: [{ device_id: 'A', access_code: 'secret' }] })
  assert.equal(catalog.value.size, 1)
  key.value = 'B'
  assert.equal(catalog.value.size, 0)
  key.value = 'A'
  devices[0].resolve(result())
  favorites[0].resolve(result({ device_id: 'old' }))
  devices[1].reject(new Error('other account'))
  favorites[1].resolve(result({ device_id: 'other' }))
  await setImmediate()
  assert.equal(catalog.value.size, 0)
  assert.equal(loading.value, true)
  assert.equal(error.value, false)
  devices[2].resolve(result({ device_id: 'new' }))
  favorites[2].resolve(result())
  await setImmediate()
  assert.deepEqual([...catalog.value.keys()], ['new'])
  key.value = ''
  send('snapshot', { devices: [{ device_id: 'signed-out' }], favorites: [] })
  assert.equal(catalog.value.size, 0)
  assert.equal(loading.value, false)
})

test('newer refresh wins and partial failures preserve the last good list until recovery', async t => {
  const { catalog, loading, error, devices, favorites, refresh } = fixture(t)
  const done = refresh()
  devices[1].resolve(result({ device_id: 'D' }))
  favorites[1].resolve(result())
  await done
  devices[0].resolve(result({ device_id: 'stale' }))
  favorites[0].resolve({ ok: false })
  await setImmediate()
  assert.equal(error.value, false)
  const retry = refresh()
  devices[2].reject(new Error('offline'))
  favorites[2].resolve(result({ device_id: 'F' }))
  await retry
  assert.equal(error.value, true)
  assert.equal(loading.value, false)
  assert.deepEqual([...catalog.value.keys()], ['D', 'F'])
  send('devices-changed', { devices: [] })
  assert.equal(error.value, false)
  assert.deepEqual([...catalog.value.keys()], ['F'])
})

test('unmount releases listeners and ignores late responses', async t => {
  const { catalog, view, devices, favorites, loading, refresh } = fixture(t)
  view.stop()
  for (const event of ['snapshot', 'devices-changed', 'favorites-changed']) {
    assert.equal(getEventListeners(userSync, event).length, 0)
  }
  devices[0].resolve(result({ device_id: 'late' }))
  favorites[0].resolve(result())
  await refresh()
  await setImmediate()
  assert.equal(devices.length, 1)
  assert.equal(catalog.value.size, 0)
  assert.equal(loading.value, false)
})
