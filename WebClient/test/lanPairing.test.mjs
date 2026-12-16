import test from 'node:test'
import assert from 'node:assert/strict'
import { createECDH, createHash, createHmac } from 'node:crypto'
import { startLanPair } from '../js/protocol/lan-pairing.js'

globalThis.location = { protocol:'http:' }
const id = '123456789'
const nonce = 'a'.repeat(32), remote = 'b'.repeat(32), client = 'c'.repeat(32)
const token = 'QDL1-'+client+'-'+'d'.repeat(32)
const hash = value => createHash('sha256').update(value).digest()
const mac = (key, value) => createHmac('sha256',key).update(value).digest()

// Independent OpenSSL-backed peer. Only the public transcript crosses this
// mock socket; the ephemeral SPAKE code is derived independently on both ends.
function localHost({ badProof = false, approved = true } = {}) {
  const host = createECDH('prime256v1')
  const pub = host.generateKeys('hex','uncompressed')
  const state = { sends:[] }
  globalThis.WebSocket = class {
    constructor() { this.reply({type:'lan_challenge',device_id:id,nonce,approval:approved}) }
    reply(data) { queueMicrotask(() => this.onmessage({data:JSON.stringify(data)})) }
    send(raw) {
      state.sends.push(raw)
      const msg = JSON.parse(raw)
      if (msg.type === 'lan_pair') {
        state.request = msg
        this.reply({type:'lan_pair_key',nonce:remote,public_key:pub})
      } else if (msg.type === 'lan_reveal') {
        const request = state.request
        const pre = ['QD-LAN-PAIR/1',id,nonce,request.public_key,msg.nonce,request.role,request.days].join('\n')
        assert.equal(request.commit,hash(pre).toString('hex'))
        const transcript = [pre,pub,remote].join('\n')
        const secret = host.computeSecret(request.public_key,'hex')
        const prk = mac(hash(transcript),secret)
        state.derive = label => mac(prk,label+'\n'+transcript+'\x01').toString('hex')
        assert.equal(msg.proof,state.derive('client'))
        this.reply({type:'lan_review',proof:badProof ? '0'.repeat(64) : state.derive('host')})
      } else {
        assert.equal(msg.type,'lan_confirm')
        assert.equal(msg.proof,state.derive('confirm'))
        this.reply({type:'lan_ready',device_id:id,role:'view',days:0,expires_at:0,trust_id:'',
          signal_token:token,client_id:'qdl_client_'+client,proof:state.derive('approved/0/'+token)})
        queueMicrotask(() => this.onclose())
      }
    }
    close() {state.closed=true}
  }
  return state
}
const pair = review => startLanPair('127.0.0.1',{role:'view',days:0,review}, new AbortController().signal)

test('pairing verifies both proofs and requires an explicit matching SAS', async () => {
  const state=localHost()
  let shown
  const result=await pair(async review => { shown=review.code; return true })
  assert.equal(shown.replace(' ',''),state.derive('sas').slice(0,10).toUpperCase())
  assert.equal(result.accessCode,'QDL1-'+state.derive('session').slice(0,32))
  assert.ok(!state.sends.join('').includes(result.accessCode))
  assert.ok(state.closed)
})

test('disabled pairing, declined comparisons and invalid proof cannot reach confirmation', async () => {
  let state=localHost({approved:false})
  await assert.rejects(pair(assert.fail),/REQUESTS_DISABLED/)
  assert.equal(state.sends.length,0)
  state=localHost({badProof:true})
  await assert.rejects(pair(assert.fail),/LAN_PROTOCOL/)
  assert.equal(state.sends.length,2)
  state=localHost()
  await assert.rejects(pair(async () => false),/REQUEST_DENIED/)
  assert.equal(state.sends.length,2)
})
