import test from 'node:test'
import assert from 'node:assert/strict'
import { makeLanFixture } from './lanFixture.mjs'
import { startLanPair, useLanTrust } from '../js/protocol/lan-pairing.js'

globalThis.location = { protocol:'http:' }
function localHost(options) {
  const {open,state} = makeLanFixture(options)
  globalThis.WebSocket = class {
    constructor() {
      this.send = open(data => queueMicrotask(() => {
        this.onmessage({data:JSON.stringify(data)})
        if (['lan_ready','lan_forgotten'].includes(data.type)) this.onclose()
      }))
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

test('LAN trust binds address, device, role and expiration, derives fresh codes and verifies revocation receipts', async () => {
  const state = localHost()
  const signal = new AbortController().signal
  const {trust} = await startLanPair('127.0.0.1',{role:'view',days:7,review:async () => true},signal)
  assert.equal(trust.secret,state.derive('trust'))
  await assert.rejects(useLanTrust('127.0.0.1:2222',trust,'view',signal),/TRUST_SCOPE/)
  await assert.rejects(useLanTrust('127.0.0.1',trust,'file',signal),/TRUST_SCOPE/)
  await assert.rejects(useLanTrust('127.0.0.1',{...trust,device:'223456789'},'view',signal),/TRUST_SCOPE/)
  assert.equal(state.sends.length,3)
  const use = (revoke=false) => useLanTrust('127.0.0.1',trust,'view',signal,{revoke})
  const first = await use()
  assert.equal(first.accessCode,state.session)
  const next = await use()
  assert.notEqual(next.accessCode,first.accessCode)
  assert.equal(next.accessCode,state.session)
  state.extend = true
  await assert.rejects(use(),/LAN_PROTOCOL/)
  state.badReceipt = true
  await assert.rejects(use(true),/LAN_PROTOCOL/)
  state.badReceipt = false
  assert.ok(await use(true))
  for (const value of [trust.secret,first.accessCode,next.accessCode]) assert.ok(!state.sends.join('').includes(value))
})
