// Real-time sync over /v1/realtime/events.
//
// First-frame auth protocol (§2.13 / T6):
//   client → {type:"auth", access_token, access_v2:true}
//   server → {type:"auth_ok", server_rev}
//   server → {type:"snapshot", server_rev, data:{devices, favorites}}
//   server → {type:"bootstrap_done", server_rev}
//   server → increments of {type:"device.*"/"favorite.*"/"session.revoked", server_rev}
//
// The transport maintains:
//   • a fresh snapshot after reconnect (presence can change without a new event)
//   • local arrays of devices/favorites (snapshot replaces, events patch — T7/T8)
//   • exponential backoff + jitter on reconnect (§2.15 / T14)
//   • proactive HTTP refresh kick on WS TOKEN_INVALID (T11)

import { userApi } from './userApi.js'

const BASE_MS   = 1000
const MAX_MS    = 30000
const JITTER_MS = 500
const MAX_CACHE_AGE = 30_000
const UNKNOWN_AFTER = 120_000

function currentOwner() {
  const id = userApi.getUserInfo()?.id
  const server = userApi.getServerUrl()
  return id && userApi.getToken() && userApi.matchesServer(server) ? JSON.stringify([server, id]) : ''
}

// Event types that carry access_code implicitly — we don't embed plaintext
// in the event data (§2.16), so the client is expected to already have it
// from snapshot/my-devices or to refetch.
const DEVICE_EVENT_TYPES = [
  'device.online.changed',
  'device.session.updated',
  'device.ownership.lost',
  'device.unbound',
  'device.bound',
  'device.added',
  'device.remark.changed',
  'device.device_name.changed',
  'device.access_code.changed',
  'device.secret.rotated',
]

const FAVORITE_EVENT_TYPES = [
  'favorite.added',
  'favorite.updated',
  'favorite.removed',
]

class UserSync extends EventTarget {
  constructor() {
    super()
    this._ws = null
    this._reconnectTimer = null
    this._stopped = true
    this._authOk = false
    this._attempt = 0
    this._serverRev = 0
    this._lastAppliedRev = 0

    // Local mirrors — consumers read via getDevices()/getFavorites() or
    // listen to 'snapshot' / 'patch' events.
    this._devices   = []
    this._favorites = []
    this._deviceRevs = new Map()
    this._owner = ''
    this._epoch = 0
    this._lastCheck = null
    this._checkFailed = false
    this._request = null
  }

  start() {
    userApi.ensureBaseUrl()
    const owner = currentOwner()
    if (this._ws || this._reconnectTimer || (this._owner && this._owner !== owner)) {
      this.stop()
    }
    if (!owner) {
      return
    }
    this._owner = owner
    this._stopped = false
    this._attempt = 0
    this._open()
  }

  stop() {
    this._stopped = true
    this._owner = ''
    this._epoch++
    this._cancelRefresh()
    clearTimeout(this._expireTimer)
    this._lastCheck = null
    this._checkFailed = false
    clearTimeout(this._reconnectTimer); this._reconnectTimer = null
    if (this._ws) {
      this._ws.onclose = null
      try { this._ws.close() } catch { /* noop */ }
      this._ws = null
    }
    this._authOk = false
    // Reset server_rev so a fresh login gets a full snapshot (not a resume
    // against a stale rev from a previous session).
    this._serverRev = 0
    this._lastAppliedRev = 0
    this._devices = []
    this._favorites = []
    this._deviceRevs.clear()
    this.dispatchEvent(new CustomEvent('snapshot', { detail: { devices: [], favorites: [] } }))
    this._notifyStatus()
  }

  // Read-only accessors the views bind to.
  getDevices()   { return this._owner && this._owner === currentOwner() ? this._devices.slice() : [] }
  getFavorites() { return this._owner && this._owner === currentOwner() ? this._favorites.slice() : [] }
  serverRev()    { return this._serverRev }
  isConnected()  { return !!(this._ws && this._authOk) }

  // An individual event confirms only one device. Only a complete, successful
  // snapshot or HTTP list may renew the timestamp for the entire account.
  presenceStatus() {
    if (this._lastCheck !== null && Date.now() - this._lastCheck >= UNKNOWN_AFTER) {
      return 'unknown'
    }
    return this._checkFailed ? 'unavailable' : ''
  }

  _notifyStatus() {
    this.dispatchEvent(new Event('presence-status'))
  }

  _confirmed() {
    this._lastCheck = Date.now()
    this._checkFailed = false
    clearTimeout(this._expireTimer)
    this._expireTimer = setTimeout(() => this._notifyStatus(), UNKNOWN_AFTER)
    this._notifyStatus()
  }

  _cancelRefresh() {
    clearTimeout(this._correctionTimer)
    this._request?.abort()
    this._request = null
  }

  // HTTP lists have no server_rev. A newer snapshot supersedes the request,
  // and per-device revisions protect concurrent patches (including removals).
  async refreshDevices({ ifStale = false } = {}) {
    userApi.ensureBaseUrl()
    const owner = currentOwner()
    if (!owner || (this._owner && this._owner !== owner)) {
      return { ok: false }
    }
    this._owner = owner
    if (ifStale && !this._checkFailed && this._lastCheck !== null &&
        Date.now() - this._lastCheck < MAX_CACHE_AGE) {
      return { ok: true, data: { items: this.getDevices() } }
    }
    this._cancelRefresh()
    const request = new AbortController()
    this._request = request
    const baseline = this._lastAppliedRev
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(15_000)])
    let result
    try {
      result = await userApi.fetchMyDevices(signal)
    } catch {
      result = { ok: false }
    }
    if (request !== this._request || owner !== currentOwner()) {
      return { ok: false }
    }
    this._request = null
    if (signal.aborted || !result?.ok || !Array.isArray(result.data?.items) || result.data.next_cursor) {
      this._checkFailed = true
      this._notifyStatus()
      return { ok: false }
    }
    const changed = id => (this._deviceRevs.get(id) || 0) > baseline
    const rows = result.data.items.filter(row =>
      typeof row?.device_id === 'string' && row.device_id.trim() && !changed(row.device_id))
    this._devices = rows.concat(this._devices.filter(row => changed(row.device_id)))
    this._confirmed()
    this._notifyDevices('devices.refreshed')
    return { ok: true, data: { items: this.getDevices() } }
  }

  // Bind an offline result to the original account and device revision.
  // Never retry a connection or turn transport/service failures into offline.
  trackConnection(deviceId) {
    const epoch = this._epoch
    const before = this._deviceRevs.get(deviceId)
    return code => {
      if (code !== 'HOST_OFFLINE' || epoch !== this._epoch || !this._owner ||
          this._owner !== currentOwner()) {
        return
      }
      const index = this._findDeviceIdx(deviceId)
      if (index < 0) {
        return
      }
      this._cancelRefresh()
      if (before === this._deviceRevs.get(deviceId)) {
        this._devices[index] = { ...this._devices[index], online: false, logged_in: false }
        this._notifyDevices('device.offline', { device_id: deviceId })
      }
      // A wall can report several failures in the same burst.
      this._correctionTimer = setTimeout(() => this.refreshDevices(), 250)
    }
  }

  _notifyDevices(type, data) {
    this.dispatchEvent(new CustomEvent('devices-changed', {
      detail: { devices: this.getDevices(), type, data },
    }))
  }

  // ------------------------------------------------------------------------

  _wsUrl() {
    let base = userApi.getServerUrl().replace(/\/+$/, '')
    if (base.startsWith('http://'))  base = base.replace(/^http:\/\//,  'ws://')
    if (base.startsWith('https://')) base = base.replace(/^https:\/\//, 'wss://')
    // §2.16: URL carries NO token/secret/code. Auth is first-frame only.
    return `${base}/v1/realtime/events`
  }

  _open() {
    this._authOk = false
    if (this._owner !== currentOwner()) {
      return this.stop()
    }
    try {
      this._ws = new WebSocket(this._wsUrl())
    } catch {
      this._scheduleReconnect()
      return
    }

    const socket = this._ws
    const current = () => socket === this._ws && this._owner === currentOwner()
    socket.onopen = () => {
      if (current()) {
        this._sendAuthFrame()
      } else {
        socket.close()
      }
    }
    socket.onmessage = e => {
      if (current()) {
        this._onMessage(e)
      }
    }
    socket.onerror = () => { /* onclose follows */ }
    socket.onclose = () => {
      if (socket !== this._ws) {
        return
      }
      this._ws = null
      const wasAuthOk = this._authOk
      this._authOk = false
      this.dispatchEvent(new CustomEvent('disconnected', { detail: { wasAuthOk } }))
      this._scheduleReconnect()
    }
  }

  _sendAuthFrame() {
    const token = userApi.getToken()
    if (!token) { try { this._ws.close() } catch { /* noop */ } return }
    const frame = { type: 'auth', access_token: token, access_v2: true }
    try { this._ws.send(JSON.stringify(frame)) }
    catch { /* next onclose handles reconnect */ }
  }

  _scheduleReconnect() {
    if (this._stopped) return
    clearTimeout(this._reconnectTimer)
    const attempt = ++this._attempt
    // Cap the exponent so we don't overflow.
    const expCap = Math.min(attempt - 1, 5)
    const delay = Math.min(BASE_MS * Math.pow(2, expCap), MAX_MS)
                + Math.floor(Math.random() * JITTER_MS)
    this._reconnectTimer = setTimeout(() => {
      if (this._stopped) return
      if (!userApi.getToken()) return
      this._open()
    }, delay)
  }

  _onMessage(event) {
    let msg
    try { msg = JSON.parse(event.data) } catch { return }
    const type = msg && msg.type
    if (!type) return

    // Track server_rev whenever the frame carries one (§2.8).
    if (typeof msg.server_rev === 'number' && msg.server_rev > this._serverRev) {
      this._serverRev = msg.server_rev
    }

    if (type === 'auth_ok') {
      this._authOk = true
      this._awaitingSnapshot = true
      this._attempt = 0
      return
    }

    if (type === 'error') {
      const code = (msg.data && msg.data.code) || ''
      if (code === 'SERVICE_UNAVAILABLE' || code === 'PRESENCE_UNAVAILABLE') {
        this._checkFailed = true
        this._notifyStatus()
      }
      this.dispatchEvent(new CustomEvent('error', { detail: { code, data: msg.data || null } }))
      // T11: TOKEN_INVALID on WS means the access_token we used is stale.
      // Kick an HTTP request so the 401→refresh cascade runs once, then
      // the reconnect picks up the new token.
      if (code === 'TOKEN_INVALID' || code === 'AUTH_INVALID') {
        userApi.fetchMe().catch(() => {})
      }
      try { this._ws.close() } catch { /* onclose handles reconnect */ }
      return
    }

    if (type === 'snapshot_required') {
      // We cannot prove a clean replay. The server keeps the connection
      // open and sends a full snapshot next for backwards compatibility
      // with older clients that treat this frame as a hint.
      return
    }

    if (type === 'snapshot') {
      if (!Array.isArray(msg.data?.devices)) {
        this._checkFailed = true
        this._notifyStatus()
        return
      }
      if (this._awaitingSnapshot && Number.isSafeInteger(msg.server_rev) && msg.server_rev > 0) {
        // A restarted server can legitimately begin at a lower revision.
        this._lastAppliedRev = this._serverRev = msg.server_rev
      } else if (!this._shouldApplyFrame(type, msg.server_rev)) {
        return
      }
      this._awaitingSnapshot = false
      this._applySnapshot(msg)
      return
    }

    if (type === 'bootstrap_done') {
      this._awaitingSnapshot = false
      if (typeof msg.server_rev === 'number' && msg.server_rev > this._lastAppliedRev) {
        this._lastAppliedRev = msg.server_rev
      }
      this.dispatchEvent(new CustomEvent('connected', { detail: { server_rev: this._serverRev } }))
      return
    }
    if (type === 'session.revoked') {
      if (!this._shouldApplyFrame(type, msg.server_rev)) return
      // The server already revoked this session family. Clear local user
      // credentials only; do not issue a second logout mutation.
      this.stop()
      this.dispatchEvent(new CustomEvent('session-revoked'))
      userApi.handleServerRevoked()
      return
    }

    if (!this._shouldApplyFrame(type, msg.server_rev)) return

    // Domain events — patch local state and notify.
    if (DEVICE_EVENT_TYPES.includes(type)) {
      this._applyDeviceEvent(type, msg.data || {})
      return
    }
    if (FAVORITE_EVENT_TYPES.includes(type)) {
      this._applyFavoriteEvent(type, msg.data || {})
      return
    }
  }

  // ----- snapshot / patch helpers ----------------------------------------

  _shouldApplyFrame(type, rev) {
    if (typeof rev !== 'number' || rev <= 0) return false
    if (rev <= this._lastAppliedRev) return false
    this._lastAppliedRev = rev
    return true
  }

  _applySnapshot(msg) {
    // T7: snapshot fully REPLACES local arrays.
    this._cancelRefresh()
    this._epoch++
    const data = msg.data || {}
    const rev = msg.server_rev || this._lastAppliedRev
    this._devices   = Array.isArray(data.devices)   ? data.devices.slice()   : []
    this._favorites = Array.isArray(data.favorites) ? data.favorites.slice() : []
    this._deviceRevs.clear()
    this._devices.forEach(d => { if (d && d.device_id) this._deviceRevs.set(d.device_id, rev) })
    this._confirmed()
    this.dispatchEvent(new CustomEvent('snapshot', {
      detail: { devices: this._devices, favorites: this._favorites, server_rev: this._serverRev },
    }))
  }

  _findDeviceIdx(deviceId) {
    return this._devices.findIndex(d => d && d.device_id === deviceId)
  }
  _findFavoriteIdx(deviceId) {
    return this._favorites.findIndex(f => f && f.device_id === deviceId)
  }

  // T8: patch local arrays, do NOT refetch on ordinary updates. The
  // server_rev gate above makes snapshot/replay/event ordering authoritative.
  _applyDeviceEvent(type, data) {
    const deviceId = data.device_id
    if (!deviceId) return
    const idx = this._findDeviceIdx(deviceId)
    const rev = this._lastAppliedRev
    const currentRev = this._deviceRevs.get(deviceId) || 0
    let dirty = false

    if (type === 'device.unbound' || type === 'device.ownership.lost') {
      if (idx >= 0) { this._devices.splice(idx, 1); dirty = true }
      this._deviceRevs.set(deviceId, rev)
    } else if (type === 'device.bound' || type === 'device.added') {
      if (idx < 0) {
        this._devices.push({ ...data })
        this._deviceRevs.set(deviceId, rev)
        dirty = true
      } else if (rev > currentRev) {
        this._devices[idx] = { ...this._devices[idx], ...data }
        this._deviceRevs.set(deviceId, rev)
        dirty = true
      }
    } else if (type === 'device.access_code.changed') {
      if (idx >= 0 && rev > currentRev) {
        this._deviceRevs.set(deviceId, rev)
        this._refreshDeviceAccessCode(deviceId, rev)
        dirty = true
      }
    } else {
      if (idx < 0) {
        this._devices.push({ ...data })
        this._deviceRevs.set(deviceId, rev)
        dirty = true
      } else if (rev > currentRev) {
        const row = { ...this._devices[idx] }
        const copyField = (k) => {
          if (Object.prototype.hasOwnProperty.call(data, k)) {
            row[k] = data[k]; dirty = true
          }
        }
        if (type === 'device.online.changed') {
          copyField('online')
          if (Object.prototype.hasOwnProperty.call(data, 'logged_in')) {
            copyField('logged_in')
          } else if (Object.prototype.hasOwnProperty.call(data, 'online')) {
            row.logged_in = !!(data.online && row.logged_in)
            dirty = true
          }
        } else if (type === 'device.session.updated') {
          copyField('logged_in'); copyField('online')
        } else if (type === 'device.remark.changed') {
          copyField('remark')
        } else if (type === 'device.device_name.changed') {
          copyField('device_name')
        } else if (type === 'device.secret.rotated') {
          dirty = true
        }
        if (dirty) {
          this._devices[idx] = row
          this._deviceRevs.set(deviceId, rev)
        }
      }
    }

    if (dirty) this._notifyDevices(type, data)
  }

  async _refreshDeviceAccessCode(deviceId, eventRev) {
    const epoch = this._epoch
    const r = await userApi.fetchMyDevice(deviceId).catch((err) => ({
      ok: false,
      error: err && err.message ? err.message : String(err),
    }))
    if (!r?.ok || !r.data?.access_code || epoch !== this._epoch || this._owner !== currentOwner() ||
        this._deviceRevs.get(deviceId) !== eventRev) return

    const idx = this._findDeviceIdx(deviceId)
    if (idx < 0) return
    this._devices[idx] = { ...this._devices[idx], access_code: r.data.access_code }
    this._notifyDevices('device.access_code.refreshed', { device_id: deviceId })
  }

  _applyFavoriteEvent(type, data) {
    const deviceId = data.device_id
    if (!deviceId) return
    const idx = this._findFavoriteIdx(deviceId)
    let dirty = false

    if (type === 'favorite.removed') {
      if (idx >= 0) { this._favorites.splice(idx, 1); dirty = true }
    } else if (type === 'favorite.added') {
      if (idx < 0) { this._favorites.push({ ...data }); dirty = true }
      else         { this._favorites[idx] = { ...this._favorites[idx], ...data }; dirty = true }
    } else if (type === 'favorite.updated') {
      if (idx >= 0) { this._favorites[idx] = { ...this._favorites[idx], ...data }; dirty = true }
      else          { this._favorites.push({ ...data }); dirty = true }
    }

    if (dirty) {
      this.dispatchEvent(new CustomEvent('favorites-changed', {
        detail: { favorites: this.getFavorites(), type, data },
      }))
    }
  }
}

export const userSync = new UserSync()
