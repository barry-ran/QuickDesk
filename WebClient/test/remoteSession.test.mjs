import assert from 'node:assert/strict'
import { test } from 'node:test'
import { accountTicket, sessionTicket } from '../src/api/deviceAccess.js'
import { openRemoteSession } from '../src/utils/remoteLauncher.js'

const server = 'wss://fixture.invalid'
const deviceId = '123456789'
const ordinary = { accessCode: 'fixture-pin', signalToken: 'fixture-token' }
const invitation = { accessCode: 'QDI1-' + 'a'.repeat(26), inviteRole: 'view', signalToken: 'fixture-token' }
const grant = sessionTicket({
  session_code: invitation.accessCode, signal_token: invitation.signalToken, invite_role: 'view',
}, 'view')

function memory(source) {
  const values = new Map(source?.values)
  return {
    values, getItem: key => values.get(key) ?? null,
    setItem: (key, value) => values.set(key, value), removeItem: key => values.delete(key),
  }
}

// Exercise the real launcher, remote.html bootstrap, history and HTTP client.
// Only browser storage, the network and the WebRTC connection are simulated.
async function launch(t, ticket, { guest = false, sameTab = false } = {}) {
  globalThis.localStorage = memory()
  globalThis.sessionStorage = memory()
  localStorage.setItem('quickdesk_signaling_url', server)
  if (!guest) {
    localStorage.setItem('quickdesk_user_info', '{"id":7}')
    localStorage.setItem('quickdesk_user_access_token', 'fixture-account')
    localStorage.setItem('quickdesk_user_refresh_token', 'fixture-refresh')
  }
  const calls = [], messages = [], attempts = []
  const elements = {
    connDevice: {}, btnRecord: {},
    phaseRetry: { hidden: true, addEventListener(_, action) { this.click = action } },
  }
  globalThis.document = {
    getElementById: id => elements[id], querySelectorAll: () => [], addEventListener() {},
  }
  const origin = 'https://web.invalid'
  let snapshot
  globalThis.window = {
    location: { origin, set href(url) { window.location = new URL(url, origin) } },
    history: { replaceState(_, __, url) { window.location = new URL(url, origin) } },
    opener: sameTab ? null : { postMessage: (data, target) => messages.push({ data, target }) },
    addEventListener(name, fn) { if (name === 'storage') this.onstorage = fn },
    open(url) {
      if (sameTab) return null
      snapshot = memory(sessionStorage)
      window.location = new URL(url, origin)
      return {}
    },
  }
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    if (url.endsWith('/ice-config')) return Response.json({ ice_servers: [] })
    calls.push({ url, body: JSON.parse(options.body), auth: options.headers.Authorization })
    if (url.endsWith('/connections')) return Response.json({}, { status: 401 })
    return Response.json({ signal_token: 'fresh-ticket' })
  })
  const { RemoteDesktopApp } = await import('../js/remote-main.js')
  assert.ok(openRemoteSession({ deviceId, ...ticket, separateWindow: true, allowSameTab: true }))
  if (!sameTab) {
    assert.equal(sessionStorage.values.size, 0)
    globalThis.sessionStorage = snapshot
  }
  async function start() {
    const app = Object.create(RemoteDesktopApp.prototype)
    Object.assign(app, {
      _log() {}, _initLogDrawer() {}, _startConnBarStats() {}, _receivedVideo: true,
      _setConnectionState() {},
      async _connect(url, id, code, token) {
        this._deviceId = id
        this._connectStartTime = Date.now()
        attempts.push({ url, id, code, token })
      },
    })
    await app.init()
    return app
  }
  const history = () => JSON.parse(localStorage.getItem('quickdesk_connection_history') || '[]')
  return { start, history, calls, messages, attempts, retry: elements.phaseRetry, origin }
}

test('新版授权按核准角色连接，只记一次历史，401、失败和手动刷新均不重放授权', async t => {
  const { start, calls, history, messages, attempts, retry, origin } = await launch(t, grant)
  const app = await start()
  assert.equal(app._initialRole, 'view')
  assert.equal(app._invite, true)
  app._onSessionStateChange({ newState: 'CONNECTED' })
  app._onSessionStateChange({ newState: 'CLOSED' })
  assert.deepEqual(messages, [{ data: { type: 'quickdesk-connected', deviceId, serverUrl: server, saved: true }, target: origin }])
  const [{ lastConnected, ...entry }] = history()
  assert.ok(lastConnected)
  assert.deepEqual(entry, { deviceId, serverUrl: server, connectCount: 1 })
  assert.equal(sessionStorage.values.size, 0)
  assert.doesNotMatch(window.location.href, /QDI1-|fixture-token|ref=/)
  app._markPhase('FAILED')
  assert.ok(retry.hidden)
  await start()
  assert.equal(attempts.length, 1)
  assert.equal(calls.length, 1)
  const [{ url, auth, body }] = calls
  assert.equal(url, 'https://fixture.invalid/v1/me/connections')
  assert.equal(auth, 'Bearer fixture-account')
  const { duration, ...result } = body
  assert.ok(duration >= 0)
  assert.deepEqual(result, { device_id: deviceId, status: 'success', error_msg: '' })
})

test('访客同页使用新版授权，成功后仅有本机历史', async t => {
  const { start, history, calls } = await launch(t, grant, { guest: true, sameTab: true })
  const app = await start()
  app._onSessionStateChange({ newState: 'CONNECTED' })
  assert.equal(history()[0].deviceId, deviceId)
  assert.deepEqual(calls, [])
  assert.equal(sessionStorage.values.size, 0)
})

test('真实邀请和局域网不写历史，旧的无归属交接也不允许重试', async t => {
  for (const ticket of [invitation, { ...ordinary, lan: { url:'ws://192.168.1.2', clientId:'fixture' } }, ordinary]) {
    const { start, history, calls, messages, retry, attempts } = await launch(t, ticket)
    if (ticket === ordinary) {
      const [[key, raw]] = sessionStorage.values
      const handoff = JSON.parse(raw)
      delete handoff.scope
      sessionStorage.setItem(key, JSON.stringify(handoff))
    }
    const app = await start()
    app._onSessionStateChange({ newState: 'CONNECTED' })
    app._markPhase('FAILED')
    assert.ok(retry.hidden)
    assert.deepEqual([history(), calls, messages], [[], [], []])
    assert.equal(sessionStorage.values.size, 0)
    await start()
    assert.equal(attempts.length, 1)
  }
})

test('兼容旧主机的账号授权可记录历史，设备码不会变为普通重试凭据', async t => {
  const api = {
    getServerUrl: () => server, getUserInfo: () => ({ id: 7 }), getToken: () => 'fixture', matchesServer: () => true,
    fetchMyDevice: async () => ({ ok: true, data: { device_id: deviceId, online: true, logged_in: true, access_code: ordinary.accessCode } }),
    verifyAccessCode: async () => ({ ok: true, data: { signal_token: ordinary.signalToken } }),
  }
  t.mock.method(globalThis, 'fetch', async () => Response.json({
    version: 2, online: true, legacy_account: true, access_code_enabled: true,
  }))
  const ticket = await accountTicket(api, deviceId, 'control')
  const { start, attempts, history, calls } = await launch(t, ticket)
  const app = await start()
  app._onSessionStateChange({ newState: 'CONNECTED' })
  assert.equal(history()[0].deviceId, deviceId)
  assert.equal(sessionStorage.values.size, 0)
  await start()
  assert.equal(attempts.length, 1)
  assert.equal(calls.length, 1)
})

test('普通码在原账号原服务下可重新验码，只取新票且不发送账号令牌', async t => {
  const { start, retry, attempts, calls } = await launch(t, ordinary)
  const app = await start()
  app._markPhase('FAILED')
  assert.equal(retry.hidden, false)
  await start()
  assert.equal(attempts[1].token, 'fresh-ticket')
  assert.deepEqual(calls, [{
    url: 'https://fixture.invalid/v1/devices/' + deviceId + '/access-code:verify',
    body: { code: ordinary.accessCode }, auth: undefined,
  }])
})

test('切换账号或服务后，旧窗口不能写入记录、验码或上传录像', async t => {
  for (const changeAccount of [true, false]) {
    const { start, calls, messages, attempts, history, retry } = await launch(t, ordinary)
    const app = await start()
    if (changeAccount) {
      localStorage.setItem('quickdesk_user_info', '{"id":8}')
      localStorage.setItem('quickdesk_user_access_token', 'other')
      window.onstorage()
    } else {
      localStorage.setItem('quickdesk_signaling_url', 'wss://other.invalid')
    }
    app._onSessionStateChange({ newState: 'CONNECTED' })
    app._onSessionStateChange({ newState: 'FAILED', reason: 'AUTH_INVALID' })
    assert.ok(retry.hidden)
    assert.ok(!app._recordingAccessToken())
    await start()
    assert.equal(attempts.length, 1)
    assert.equal(sessionStorage.values.size, 0)
    assert.deepEqual([history(), calls, messages], [[], [], []])
  }
})

test('交接后或等待 ICE 配置时切换账号，未启动的授权连接终止', async t => {
  for (const duringIce of [false, true]) {
    const { start, calls, attempts } = await launch(t, grant)
    function changeAccount() {
      localStorage.setItem('quickdesk_user_info', '{"id":8}')
      localStorage.setItem('quickdesk_user_access_token', 'other')
    }
    if (duringIce) {
      t.mock.method(globalThis, 'fetch', async url => {
        calls.push(url)
        changeAccount()
        window.onstorage()
        return Response.json({ ice_servers: [] })
      })
    } else {
      changeAccount()
    }
    await start()
    assert.deepEqual(calls, duringIce ? ['https://fixture.invalid/v1/ice-config'] : [])
    assert.equal(attempts.length, 0)
    assert.equal(sessionStorage.values.size, 0)
  }
})
