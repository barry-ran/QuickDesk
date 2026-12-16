// Copyright 2026 QuickDesk Authors
// Run by LanSignalTest only. stdin/stdout are private pipes to the Qt test.
import { createInterface } from 'node:readline'
import { requestLan } from '../../WebClient/js/protocol/lan-access.js'
import { startLanPair, useLanTrust } from '../../WebClient/js/protocol/lan-pairing.js'
import { getSharedSecretHash, sha256 } from '../../WebClient/js/auth/auth-util.js'

if (!globalThis.WebSocket || !globalThis.crypto?.subtle) process.exit(77)
globalThis.location = { protocol:'http:' }
const input = createInterface({ input:process.stdin })
const lines = input[Symbol.asyncIterator]()
const read = async () => JSON.parse((await lines.next()).value)
const emit = message => process.stdout.write(JSON.stringify(message) + '\n')
const signal = AbortSignal.timeout(12000)
const requireTrue = ok => { if (!ok) throw new Error('Unexpected loopback result') }

// Redeem the real ticket on the V1 socket. Only a synthetic IQ is exchanged.
// The Qt test checks the verifier digest and role before allowing the next step.
async function redeem(session, url, stage) {
  requireTrue(session.lan.url === url && session.deviceId === '123456789')
  const verifier = await getSharedSecretHash(session.deviceId, session.deviceId + session.accessCode)
  const digest = Buffer.from(await sha256(verifier)).toString('hex')
  const socket = new WebSocket(url + '/v1/realtime/signal')
  const closed = new Promise(resolve => { socket.onclose = resolve })
  await new Promise((resolve, reject) => {
    socket.onerror = reject
    closed.then(reject)
    signal.addEventListener('abort',reject,{ once:true })
    socket.onopen = () => socket.send(JSON.stringify({
      type:'auth', role:'client', client_id:session.lan.clientId,
      device_id:session.deviceId, signal_token:session.signalToken
    }))
    socket.onmessage = ({data}) => {
      const frame = JSON.parse(data)
      if (frame.type === 'auth_ok') {
        emit({ stage, digest })
        socket.send(JSON.stringify({ payload:'<iq/>' }))
      } else if (frame.client_id === session.lan.clientId && frame.payload === '<ok/>') {
        resolve()
      } else reject()
    }
  })
  return { socket, closed }
}

async function run() {
  const {port,code} = await read()
  requireTrue(Number.isInteger(port) && port >= 1024 && port <= 65535)
  const address = '127.0.0.1:' + port
  const url = 'ws://' + address
  const byCode = await requestLan(address, code, signal)
  const strong = await redeem(byCode, url, 'strong')
  strong.socket.close()
  await strong.closed

  const first = await startLanPair(address, {
    role:'view', days:7,
    async review({device,code,role,days}) {
      emit({stage:'review', device, sas:code.replace(' ',''), role, days})
      return (await read()).accepted === true
    }
  }, signal)
  const paired = await redeem(first, url, 'paired')
  paired.socket.close()
  await paired.closed
  const trust = first.trust
  requireTrue(trust.role === 'view' && trust.days === 7)
  const second = await useLanTrust(address, trust, 'view', signal)
  requireTrue(second.accessCode !== first.accessCode && second.signalToken !== first.signalToken)
  const resumed = await redeem(second, url, 'resumed')
  requireTrue(await useLanTrust(address, trust, 'view', signal, {revoke:true}))
  await resumed.closed
  const rejected = await useLanTrust(address, trust, 'view', signal).then(
    () => false, error => error.message === 'TRUST_INVALID')
  requireTrue(rejected)
  emit({stage:'revoked'})
}

// No access codes, tickets or credentials on the command line or in logs.
const deadline = setTimeout(() => process.exit(2), 14000)
try {
  await run()
} catch {
  process.exit(1)
} finally {
  clearTimeout(deadline)
  input.close()
}
