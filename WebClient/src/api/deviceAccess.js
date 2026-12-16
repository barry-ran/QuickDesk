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
      if (path === '/capabilities' && [404,405,501].includes(response.status)) return { legacy: true }
      throw new Error(result?.code || 'ACCESS_FAILED')
    }
    return result
  }
  async function capabilities(signal) {
    const info = await request('/capabilities', undefined, signal)
    if (info?.legacy === true || (info?.version === 2 && info.legacy_host && info.access_code_enabled)) return { legacy: true }
    if (info?.version !== 2) throw new Error('ACCESS_UNSUPPORTED')
    if (!info.online) throw new Error('HOST_OFFLINE')
    if (!info.host_supported) throw new Error('ACCESS_UNSUPPORTED')
    return info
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
  return { capabilities, password, manual }
}

export function sessionTicket(result, role) {
  if (!result?.signal_token || !/^QDI1-[a-f0-9]{26}$/.test(result.session_code) || result.invite_role !== role) {
    throw new Error('ACCESS_FAILED')
  }
  return { signalToken: result.signal_token, accessCode: result.session_code, inviteRole: result.invite_role }
}
