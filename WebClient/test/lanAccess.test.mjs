import test from 'node:test'
import assert from 'node:assert/strict'
import { createHmac } from 'node:crypto'
import { lanAddress, localCandidate, localSDP, proveLan, validLanSession } from '../js/protocol/lan-access.js'

test('LAN access accepts only exact local IPv4 endpoints and refuses mixed content', () => {
  for (const value of ['127.1','192.168.1.01','10.0.0.1:0','10.0.0.1:65536','wss://host.test','8.8.8.8','172.32.0.1','10.0.0.1/path']) {
    assert.throws(() => lanAddress(value,'http:'))
  }
  assert.equal(lanAddress('192.168.1.3','http:'),'ws://192.168.1.3:53211')
  assert.throws(() => lanAddress('127.0.0.1','https:'),/LAN_MIXED/)
  assert.equal(lanAddress('wss://10.1.2.3:1234','https:'),'wss://10.1.2.3:1234')
})
test('LAN challenge and single use client identifiers match the desktop wire format', async () => {
  const code='QDL1-'+'a'.repeat(32),id='123456789',nonce='b'.repeat(32)
  assert.equal(await proveLan(code,id,nonce),createHmac('sha256',code).update('QD-LAN/1\n'+id+'\n'+nonce).digest('hex'))
  const token='QDL1-'+nonce+'-'+'c'.repeat(32)
  assert.ok(validLanSession(id,code,token,'qdl_client_'+nonce))
  assert.equal(validLanSession(id,code,token,'qdl_client_fake'),false)
})
test('both SDP and trickled LAN candidates exclude public, relay and reflexive endpoints', () => {
  const sample='candidate:1 1 udp 1 10.0.0.2 52345 typ host'
  assert.ok(localCandidate(sample))
  for (const line of [sample.replace('host','relay'),sample.replace('host','srflx'),sample.replace('10.0.0.2','1.2.3.4')]) {
    assert.equal(localCandidate(line),false)
    assert.equal(localSDP('a='+line+'\r\na='+sample+'\r\n'),'a='+sample+'\r\n')
  }
})
