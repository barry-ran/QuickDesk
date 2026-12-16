import { hmacSha256 } from '../auth/auth-util.js'

export function privateIPv4(address) {
  const parts = address.split('.')
  if (parts.length !== 4 || parts.some(n => !/^(0|[1-9][0-9]{0,2})$/.test(n) || Number(n) > 255)) return false
  const [a,b] = parts.map(Number)
  return address === '127.0.0.1' || a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168)
}

export function lanAddress(address, protocol = location.protocol) {
  const match = /^(?:(wss?):\/\/)?([\d.]+)(?::([1-9][0-9]{0,4}))?\/?$/.exec(address.trim())
  if (!match || !privateIPv4(match[2]) || +match[3] > 65535) throw new Error('LAN_ADDRESS')
  const scheme = match[1] || 'ws'
  if (protocol === 'https:' && scheme !== 'wss') throw new Error('LAN_MIXED')
  return scheme + '://' + match[2] + ':' + (match[3] || '53211')
}

export function localCandidate(text) {
  const fields = text.trim().split(/\s+/)
  return fields[6] === 'typ' && fields[7] === 'host' &&
    (privateIPv4(fields[4]) || /^[a-z\d-]+\.local\.?$/i.test(fields[4]))
}

export function localSDP(sdp) {
  return sdp.split('\n').filter(line => !/^a=candidate:/i.test(line) || localCandidate(line)).join('\n')
}

export function validLanSession(id, code, token, client) {
  return /^\d{9}$/.test(id) && /^QDL1-[0-9a-f]{32}$/.test(code) &&
    /^QDL1-[0-9a-f]{32}-[0-9a-f]{32}$/.test(token) && client === 'qdl_client_' + token.slice(5,37)
}

export async function proveLan(code, device, nonce) {
  const utf = new TextEncoder()
  const mac = await hmacSha256(utf.encode(code),utf.encode(['QD-LAN/1',device,nonce].join('\n')))
  return Array.from(mac,b => b.toString(16).padStart(2,'0')).join('')
}

export function requestLan(address, code, signal) {
  const url = lanAddress(address)
  if (!/^QDL1-[0-9a-f]{32}$/.test(code)) throw new Error('LAN_CODE')
  return new Promise((resolve,reject) => {
    signal.throwIfAborted()
    const ws = new WebSocket(url + '/v1/lan')
    let id, sent = false, done = false
    const timer = setTimeout(fail, 10000)
    function close() {
      done = true
      clearTimeout(timer)
      signal.removeEventListener('abort',fail)
      ws.close()
    }
    function fail() {
      if (done) return
      close()
      reject(new Error('LAN_FAILED'))
    }
    signal.addEventListener('abort',fail,{ once:true })
    ws.onerror = ws.onclose = fail
    ws.onmessage = async ({ data }) => {
      if (done) return
      try {
        const frame = JSON.parse(data)
        if (!id && frame.type === 'lan_challenge' && typeof frame.device_id === 'string' &&
            /^\d{9}$/.test(frame.device_id) && /^[a-f0-9]{32}$/.test(frame.nonce)) {
          id = frame.device_id
          const proof = await proveLan(code,id,frame.nonce)
          if (done) return
          sent = true
          ws.send(JSON.stringify({ type:'lan_proof', proof }))
        } else if (sent && frame.type === 'lan_ready' && id === frame.device_id &&
                   validLanSession(id,code,frame.signal_token,frame.client_id)) {
          close()
          resolve({ deviceId:id, accessCode:code, signalToken:frame.signal_token, lan:{ url, clientId:frame.client_id } })
        } else fail()
      } catch { fail() }
    }
  })
}
