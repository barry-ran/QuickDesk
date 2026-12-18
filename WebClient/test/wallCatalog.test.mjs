import assert from 'node:assert/strict'
import { getEventListeners } from 'node:events'
import { test } from 'node:test'
import { setImmediate } from 'node:timers/promises'
import { computed, effectScope, ref } from 'vue'

const storage = new Map([
  ['quickdesk_signaling_url', 'wss://fixture.invalid'],
  ['quickdesk_user_info', '{"id":7}'],
  ['quickdesk_user_access_token', 'fixture'],
])
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: key => storage.get(key) } })
const { useWallCatalog } = await import('../src/utils/wallCatalog.js')
const { userApi } = await import('../src/api/userApi.js')
const { userSync } = await import('../src/api/userSync.js')

const result = (...items) => ({ ok: true, data: { items } })
const receive = (type, data, server_rev = userSync.serverRev() + 1) =>
  userSync._onMessage({ data: JSON.stringify({ type, data, server_rev }) })
const send = (type, detail) => userSync.dispatchEvent(new CustomEvent(type, { detail }))

function fixture(t, initial = 'A', trusts) {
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
  const state = view.run(() => useWallCatalog(computed(() => key.value), trusts))
  t.after(() => {
    view.stop()
    userSync.stop()
  })
  return { key, view, ...state, ...requests }
}

test('我的设备按来源走账号授权，不读取列表旧码或同 ID 收藏密码', async t => {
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
  assert.equal(catalog.value.get('B').account, true)
  assert.equal(catalog.value.get('B').accessCode, '')
  assert.deepEqual(catalog.value.get('D'), {
    id: 'D', name: 'Lab', account: true, accessCode: '', remoteOs: 'linux', offline: true,
  })
  assert.deepEqual(catalog.value.get('C'), {
    id: 'C', name: 'Room 2', accessCode: 'saved', remoteOs: '', offline: false,
  })
})

test('先返回的收藏不能冒充自有设备，浏览器授权读取失败不妨碍账号连接', async t => {
  const trusts = { ready: ref(false), failed: ref(false), rows: ref(new Map()) }
  const { devices, favorites, catalog } = fixture(t, 'A', trusts)
  favorites[0].resolve(result({device_id:'A', access_password:'old'}, {device_id:'B', access_password:'saved'}))
  await setImmediate()
  assert.equal(catalog.value.size, 0)
  devices[0].resolve(result({device_id:'A', online:true, logged_in:true}))
  await setImmediate()
  assert.equal(catalog.value.get('A').account, true)
  assert.equal(catalog.value.has('B'), false)
  trusts.failed.value = true
  trusts.ready.value = true
  assert.equal(catalog.value.get('A').accessCode, '')
  assert.equal(catalog.value.has('B'), false)
  trusts.rows.value = new Map([['A',{role:'view'}], ['B',{role:'view'}]])
  trusts.failed.value = false
  assert.equal(catalog.value.get('A').trust, undefined)
  assert.equal(catalog.value.get('B').trust.role, 'view')
  assert.equal(catalog.value.get('B').accessCode, '')
})

test('设备列表尚未确认归属时不能用同 ID 收藏里的旧访问码', async t => {
  const { devices, favorites, catalog } = fixture(t)
  favorites[0].resolve(result({device_id:'A', access_password:'old'}))
  await setImmediate()
  assert.equal(catalog.value.size, 0)
  devices[0].resolve(result({device_id:'A', online:true, logged_in:true}))
  await setImmediate()
  assert.equal(catalog.value.get('A').account, true)
  assert.equal(catalog.value.get('A').accessCode, '')
})

test('账号设备快照和增量均不缓存旧码，换码事件不额外获取明文', async t => {
  const { catalog, devices, favorites } = fixture(t)
  const detail = t.mock.method(userApi, 'fetchMyDevice', async () => ({ ok:true, data:{access_code:'old'} }))
  const row = {device_id:'A', online:true, logged_in:true, access_code:'old'}
  devices[0].resolve(result(row))
  favorites[0].resolve(result())
  await setImmediate()
  assert.equal(userSync.getDevices()[0].access_code, undefined)
  receive('snapshot', {devices:[row], favorites:[]})
  receive('device.bound', row)
  receive('device.access_code.changed', {device_id:'A'})
  await setImmediate()
  assert.equal(detail.mock.callCount(), 0)
  assert.equal(userSync.getDevices()[0].access_code, undefined)
  assert.equal(catalog.value.get('A').account, true)
  assert.equal(catalog.value.get('A').accessCode, '')
})

test('a snapshot supersedes pending lists, and each incremental update supersedes only its own list', async t => {
  const { catalog, loading, error, devices, favorites, refresh } = fixture(t)
  receive('snapshot', { devices: [{ device_id: 'A', online: true }], favorites: [] })
  assert.equal(loading.value, false)
  devices[0].resolve(result({ device_id: 'stale' }))
  favorites[0].reject(new Error('old error'))
  await setImmediate()
  assert.deepEqual([...catalog.value.keys()], ['A'])
  assert.equal(error.value, false)

  const done = refresh()
  receive('device.online.changed', { device_id: 'A', online: false })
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

test('丢失推送后按需校准，异常保留旧值，过期显示未知，后续恢复', async t => {
  t.mock.timers.enable({ apis: ['Date', 'setInterval', 'setTimeout'], now: 1000 })
  const { devices, catalog, presence, online, favorites, view } = fixture(t)
  const device = { device_id: 'A', online: true, logged_in: true }
  devices[0].resolve(result(device))
  favorites[0].resolve(result())
  await setImmediate()
  t.mock.timers.tick(29_999)
  await userSync.refreshDevices({ ifStale: true })
  assert.equal(devices.length, 1)
  t.mock.timers.tick(1)
  const update = userSync.refreshDevices({ ifStale: true })
  devices[1].resolve({ ok: false, status: 503, code: 'PRESENCE_UNAVAILABLE' })
  await update
  assert.equal(presence.value, 'unavailable')
  assert.equal(catalog.value.get('A').offline, false)
  t.mock.timers.tick(30_000)
  devices[2].reject(new Error('network unavailable'))
  await setImmediate()
  assert.equal(online.value.has('A'), true)
  t.mock.timers.tick(60_000)
  assert.equal(presence.value, 'unknown')
  assert.equal(catalog.value.get('A').unknown, true)
  assert.equal(online.value.has('A'), false)
  devices[3].resolve(result({ ...device, online: false }))
  await setImmediate()
  assert.equal(presence.value, '')
  assert.equal(catalog.value.get('A').offline, true)
  view.stop()
  t.mock.timers.tick(60_000)
  assert.equal(devices.length, 4)
})

test('明确离线只修改目标，合并后续查询，早先请求和跨账号结果无效', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const { devices, catalog, favorites } = fixture(t)
  const rows = ['A', 'B'].map(device_id => ({ device_id, online: true, logged_in: true }))
  devices[0].resolve(result(...rows))
  favorites[0].resolve(result())
  await setImmediate()
  const report = userSync.trackConnection('A')
  report('SERVICE_UNAVAILABLE')
  report('PRESENCE_UNAVAILABLE')
  report('NETWORK_ERROR')
  assert.equal(catalog.value.get('A').offline, false)
  const pending = userSync.refreshDevices()
  report('HOST_OFFLINE')
  report('HOST_OFFLINE')
  devices[1].resolve(result(...rows))
  await pending
  assert.equal(catalog.value.get('A').offline, true)
  assert.equal(catalog.value.get('B').offline, false)
  t.mock.timers.tick(250)
  assert.equal(devices.length, 3)
  receive('device.online.changed', { device_id: 'A', online: true, logged_in: true })
  receive('device.unbound', { device_id: 'B' })
  devices[2].resolve(result({ ...rows[0], online: false }, rows[1]))
  await setImmediate()
  assert.equal(catalog.value.get('A').offline, false)
  assert.equal(catalog.value.has('B'), false)
  userSync.stop()
  const reload = userSync.refreshDevices()
  devices[3].resolve(result(...rows))
  await reload
  report('HOST_OFFLINE')
  assert.equal(catalog.value.get('A').offline, false)
  t.mock.timers.tick(250)
  assert.equal(devices.length, 4)
})

test('事件通道重连请求全量快照，接受重置版本，忽略旧通道延迟帧', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const original = globalThis.WebSocket
  const sockets = []
  globalThis.WebSocket = class {
    constructor() { sockets.push(this) }
    send(raw) { this.auth = JSON.parse(raw) }
    close() { this.onclose?.() }
    emit(type, server_rev, online) {
      const data = { devices: [{ device_id: 'A', online, logged_in: online }], favorites: [] }
      this.onmessage({ data: JSON.stringify({ type, server_rev, data }) })
    }
  }
  t.after(() => {
    userSync.stop()
    globalThis.WebSocket = original
  })
  userSync.start()
  sockets[0].onopen()
  sockets[0].emit('auth_ok', 45)
  sockets[0].emit('snapshot', 46, true)
  sockets[0].close()
  assert.equal(userSync.getDevices()[0].online, true)
  t.mock.timers.tick(1500)
  sockets[1].onopen()
  assert.equal(sockets[1].auth.since_rev, undefined)
  sockets[1].emit('auth_ok', 1)
  sockets[1].emit('snapshot', 2, false)
  sockets[0].emit('snapshot', 90, true)
  assert.equal(userSync.getDevices()[0].online, false)
  assert.equal(userSync.serverRev(), 2)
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
  for (const event of ['snapshot', 'devices-changed', 'favorites-changed', 'presence-status']) {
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
