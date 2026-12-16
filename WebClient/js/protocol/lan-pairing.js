import { hmacSha256, sha256 } from '../auth/auth-util.js'
import { lanAddress, validLanSession } from './lan-access.js'

const encoder = new TextEncoder()
const utf8 = text => encoder.encode(text)
const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')
const bytes = value => Uint8Array.from(value.match(/../g), b => parseInt(b,16))
const roles = ['view','file','control']
const failure = code => new Error(code || 'LAN_PROTOCOL')

function validHex(value, length) {
  return typeof value === 'string' && value.length === length && /^[a-f0-9]+$/.test(value)
}
function matches(value, expected) {
  if (!validHex(value, expected.length * 2)) return false
  const received = bytes(value)
  let diff = 0
  for (let i = 0; i < expected.length; ++i) diff |= received[i] ^ expected[i]
  return diff === 0
}

// The commitment fixes the applicant's key and random value before the host
// reveals its own key. Bind both nonces, authorization and device to the SAS.
async function pairing(device, nonce, role, days) {
  const pair = await crypto.subtle.generateKey({ name:'ECDH', namedCurve:'P-256' }, false, ['deriveBits'])
  const pub = hex(new Uint8Array(await crypto.subtle.exportKey('raw',pair.publicKey)))
  const own = hex(crypto.getRandomValues(new Uint8Array(16)))
  const preimage = ['QD-LAN-PAIR/1',device,nonce,pub,own,role,String(days)].join('\n')
  const commit = hex(await sha256(utf8(preimage)))
  async function reveal(frame) {
    if (frame.type !== 'lan_pair_key' || !validHex(frame.public_key,130) ||
        !frame.public_key.startsWith('04') || !validHex(frame.nonce,32)) throw failure()
    const host = await crypto.subtle.importKey('raw',bytes(frame.public_key),{ name:'ECDH', namedCurve:'P-256' },false,[])
    const shared = new Uint8Array(await crypto.subtle.deriveBits({name:'ECDH', public:host},pair.privateKey,256))
    const transcript = [preimage,frame.public_key,frame.nonce].join('\n')
    const prk = await hmacSha256(await sha256(utf8(transcript)),shared)
    shared.fill(0)
    const derive = label => hmacSha256(prk,utf8(label+'\n'+transcript+'\x01'))
    return { derive, message:{ type:'lan_reveal', nonce:own, proof:hex(await derive('client')) } }
  }
  return { reveal, message:{ type:'lan_pair', public_key:pub, role, days, commit } }
}

export async function startLanPair(address, { role, days, review }, signal) {
  if (!roles.includes(role) || ![0,1,7,30].includes(days)) throw failure()
  if (!globalThis.crypto?.subtle) throw failure('LAN_SECURITY')
  const url = lanAddress(address)
  return exchange(url, signal, 90000, async ({ challenge, send, read }) => {
    if (challenge.approval !== true) throw failure('REQUESTS_DISABLED')
    const id = challenge.device_id
    const pair = await pairing(id,challenge.nonce,role,days)
    send(pair.message)
    const reply = await pair.reveal(await read())
    send(reply.message)
    const frame = await read()
    if (frame.type !== 'lan_review' || !matches(frame.proof,await reply.derive('host'))) throw failure()
    const sas = hex(await reply.derive('sas')).slice(0,10).toUpperCase()
    signal.throwIfAborted()
    const accepted = await review({ device:id, code:sas.slice(0,5)+' '+sas.slice(5), role,days })
    if (!accepted) throw failure('REQUEST_DENIED')
    send({type:'lan_confirm',proof:hex(await reply.derive('confirm'))})
    const ready = await read()
    const session = await approved(ready,id,role,url,reply.derive)
    if (ready.days !== days || (!days && (ready.expires_at !== 0 || ready.trust_id))) throw failure()
    if (days) {
      const trustId = hex(await reply.derive('id')).slice(0,32)
      if (ready.trust_id !== trustId || !Number.isSafeInteger(ready.expires_at) ||
          ready.expires_at * 1000 <= Date.now() || ready.expires_at * 1000 > Date.now()+days*86400000+300000) throw failure()
      session.trust = {id:trustId, secret:hex(await reply.derive('trust')), url, device:id, role, days,
        expires_at:new Date(ready.expires_at * 1000).toISOString()}
    }
    return session
  })
}

export async function useLanTrust(address, trust, role, signal, { revoke = false } = {}) {
  const url = lanAddress(address)
  if (!globalThis.crypto?.subtle) throw failure('LAN_SECURITY')
  if (!trust || trust.url !== url || !roles.includes(role) || trust.role !== role) throw failure('TRUST_SCOPE')
  if (!validHex(trust.secret,64) || !validHex(trust.id,32) || ![1,7,30].includes(trust.days) ||
      !(Date.parse(trust.expires_at) > Date.now())) throw failure('TRUST_INVALID')
  return exchange(url, signal, 10000, async ({ challenge, send, read }) => {
    const id = challenge.device_id
    if (id !== trust.device) throw failure('TRUST_SCOPE')
    const nonce = hex(crypto.getRandomValues(new Uint8Array(16)))
    const transcript = ['QD-LAN-TRUST/1',id,challenge.nonce,trust.id,nonce,role].join('\n')
    const key = bytes(trust.secret)
    try {
      const derive = label => hmacSha256(key,utf8(label+'\n'+transcript))
      const proof = hex(await derive(revoke ? 'forget' : 'client'))
      send({type: revoke ? 'lan_forget' : 'lan_trust', trust_id:trust.id, nonce, role, proof})
      const frame = await read()
      if (revoke) {
        if (frame.type !== 'lan_forgotten' || !matches(frame.proof,await derive('forgotten'))) throw failure()
        return true
      }
      if (frame.trust_id !== trust.id || frame.days !== trust.days ||
          frame.expires_at !== Date.parse(trust.expires_at)/1000 || frame.expires_at * 1000 <= Date.now()) throw failure()
      return await approved(frame,id,role,url,derive)
    } finally {
      key.fill(0)
    }
  })
}

async function approved(frame,id,role,url,derive) {
  const token = frame.signal_token
  const accessCode = 'QDL1-'+hex(await derive('session')).slice(0,32)
  if (frame.type !== 'lan_ready' || frame.role !== role || frame.device_id !== id ||
      !validLanSession(id,accessCode,token,frame.client_id) ||
      !matches(frame.proof,await derive('approved/'+frame.expires_at+'/'+token))) throw failure()
  return {deviceId:id, signalToken:token, accessCode,lan:{url,clientId:frame.client_id}}
}

function exchange(url,signal,timeout,operation) {
  return new Promise((resolve,reject) => {
    signal.throwIfAborted()
    const socket = new WebSocket(url+'/v1/lan')
    const timer = setTimeout(() => finish(failure('REQUEST_EXPIRED')),timeout)
    let waiting, done = false, finalPacket = false
    const cancel = () => finish(signal.reason)
    function finish(error, value) {
      if (done) return
      done = true
      clearTimeout(timer)
      signal.removeEventListener('abort',cancel)
      socket.close()
      if (error) {
        waiting?.reject(error)
        reject(error)
      } else resolve(value)
    }
    function send(frame) {
      if (done || signal.aborted) throw failure('LAN_FAILED')
      socket.send(JSON.stringify(frame))
    }
    function read() {
      if (done || waiting) throw failure()
      return new Promise((resolve,reject) => { waiting={resolve,reject} })
    }
    signal.addEventListener('abort',cancel,{ once:true })
    socket.onerror = socket.onclose = () => { if (!finalPacket) finish(failure('LAN_FAILED')) }
    socket.onmessage = ({data}) => {
      try {
        if (done || typeof data !== 'string' || data.length > 8192) throw failure()
        const frame = JSON.parse(data)
        if (frame.type === 'error') {
          const code = { denied:'REQUEST_DENIED',busy:'REQUEST_BUSY',timeout:'REQUEST_EXPIRED',auth_failed:'LAN_FAILED',
            trust_expired:'TRUST_INVALID',storage:'TRUST_STORAGE',protocol:'LAN_PROTOCOL',unsupported:'ACCESS_UNSUPPORTED' }
          throw failure(code[frame.code] || 'LAN_FAILED')
        }
        if (!waiting) throw failure()
        finalPacket = frame.type === 'lan_ready' || frame.type === 'lan_forgotten'
        waiting.resolve(frame)
        waiting = null
      } catch (error) { finish(error) }
    }
    read().then(challenge => {
      if (challenge.type !== 'lan_challenge' || typeof challenge.device_id !== 'string' ||
          !/^\d{9}$/.test(challenge.device_id) || !validHex(challenge.nonce,32)) throw failure()
      return operation({challenge,send,read})
    }).then(value => finish(null,value),error => finish(error))
  })
}
