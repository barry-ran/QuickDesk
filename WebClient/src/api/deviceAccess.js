// Public access methods never attach account credentials. The returned SPAKE
// code and ticket are a one-use pair, not a replacement device password.
export function secureEndpoint(server) {
  try {
    const url = new URL(server)
    if (url.username || url.password || url.hash || url.search) return false
    const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
    return url.protocol === 'wss:' || (url.protocol === 'ws:' && loopback)
  } catch { return false }
}

export function accessEndpoint(server, id) {
  if (!secureEndpoint(server)) throw new Error('INSECURE_SERVER')
  const legacyServer = Symbol()
  const base = server.replace(/^ws/, 'http').replace(/\/+$/, '') + '/v1/devices/' + encodeURIComponent(id) + '/access'
  async function request(path, body, signal) {
    const timeout = AbortSignal.timeout(15000)
    const response = await fetch(base + path, {
      method: body === undefined ? 'GET' : 'POST', credentials: 'omit', cache: 'no-store', redirect: 'error',
      signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
      ...(body === undefined ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
    })
    const result = await response.json().catch(() => null)
    if (!response.ok) {
      if (path === '/capabilities' && [404,405,501].includes(response.status) && !result?.code) return legacyServer
      throw new Error(result?.code || (response.status === 503 ? 'SERVICE_UNAVAILABLE' : 'ACCESS_FAILED'))
    }
    return result
  }
  async function capabilities(signal) {
    const info = await request('/capabilities', undefined, signal)
    if (info === legacyServer) return { legacy:true }
    if (info?.version !== 2) throw new Error('ACCESS_UNSUPPORTED')
    if (info.online === false) throw new Error('HOST_OFFLINE')
    if (info.online !== true) throw new Error('PRESENCE_UNAVAILABLE')
    if (info.legacy_account === true && info.access_code_enabled === true)
      return { legacy:true }
    if (info.host_supported !== true || info.legacy_host) throw new Error('ACCESS_UNSUPPORTED')
    return { legacy:false, password_set:info.password_set === true, allow_requests:info.allow_requests === true }
  }
  async function password(value, role, signal) {
    const info = await capabilities(signal)
    if (info.legacy || !info.password_set) throw new Error('PASSWORD_UNAVAILABLE')
    return request('/connect', { method: 'password', password: value, role }, signal)
  }
  async function manual({ role, name, trustDays = 0 }, signal, onWait) {
    const info = await capabilities(signal)
    if (info.legacy || !info.allow_requests) throw new Error('REQUESTS_DISABLED')
    const pending = await request('/requests', { role, name, trust_days: trustDays }, signal)
    if (!pending?.id || !pending.poll_token) throw new Error('ACCESS_FAILED')
    const resource = '/requests/' + encodeURIComponent(pending.id)
    const proof = { poll_token: pending.poll_token }
    const until = Date.now() + 60000
    let completed = false
    try {
      while (Date.now() < until) {
        onWait(Math.ceil((until - Date.now()) / 1000))
        await new Promise((resolve, reject) => {
          signal.throwIfAborted()
          const timer = setTimeout(() => { signal.removeEventListener('abort', abort); resolve() }, 2000)
          function abort() { clearTimeout(timer); reject(signal.reason) }
          signal.addEventListener('abort', abort, { once: true })
        })
        const reply = await request(resource + '/poll', proof, signal)
        signal.throwIfAborted()
        if (reply?.status === 'approved') {
          completed = true
          return reply
        }
        if (reply?.status === 'denied') {
          completed = true
          throw new Error('REQUEST_DENIED')
        }
        if (reply?.status !== 'pending') throw new Error('ACCESS_FAILED')
      }
      throw new Error('REQUEST_EXPIRED')
    } finally {
      if (!completed) request(resource + '/cancel', proof).catch(() => {})
    }
  }
  async function trusted(trust, role, signal) {
    const info = await capabilities(signal)
    if (info.legacy) throw new Error('ACCESS_UNSUPPORTED')
    if (trust.role !== 'control' && role !== trust.role) throw new Error('TRUST_SCOPE')
    return request('/connect', { method:'trusted', role, trust_id:trust.id, trust_secret:trust.secret }, signal)
  }
  return { capabilities, password, manual, trusted }
}

export function sessionTicket(result, role) {
  if (!result?.signal_token || !/^QDI1-[a-f0-9]{26}$/.test(result.session_code) || result.invite_role !== role) {
    throw new Error('ACCESS_FAILED')
  }
  return { signalToken: result.signal_token, accessCode: result.session_code, inviteRole: result.invite_role }
}

export async function accountTicket(api, id, role, signal) {
  const server = api.getServerUrl()
  const owner = api.getUserInfo()?.id
  const token = api.getToken()
  const current = () => owner && owner === api.getUserInfo()?.id && token && token === api.getToken() &&
    server === api.getServerUrl() && api.matchesServer(server) && !signal?.aborted
  if (!current()) throw new Error('UNAUTHORIZED')
  const info = await accessEndpoint(server, id).capabilities(signal)
  if (!current()) throw new Error('UNAUTHORIZED')
  if (info.legacy) {
    // Only a positive compatibility check permits reading a V1 device secret.
    const legacy = await api.fetchMyDevice(id, { legacy: true, signal })
    const code = legacy.data?.access_code
    if (!current()) throw new Error('UNAUTHORIZED')
    if (!legacy.ok) throw new Error(legacy.code || 'ACCESS_FAILED')
    if (legacy.data?.device_id !== id) throw new Error('ACCESS_FAILED')
    if (legacy.data.online === false) throw new Error('HOST_OFFLINE')
    if (!code || !legacy.data.logged_in) throw new Error('ACCESS_FAILED')
    const result = await api.verifyAccessCode(id, code, { signal })
    if (!current()) throw new Error('UNAUTHORIZED')
    if (!result.ok) throw new Error(result.code || 'ACCESS_FAILED')
    if (!result.data?.signal_token) throw new Error('ACCESS_FAILED')
    return { signalToken: result.data.signal_token, accessCode: code }
  }
  const result = await api.accountConnect(id, role, signal)
  if (!current() || !result.ok) throw new Error(result.code || 'ACCESS_FAILED')
  return sessionTicket(result.data,role)
}
