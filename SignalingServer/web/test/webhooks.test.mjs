import assert from 'node:assert/strict'
import test from 'node:test'
import { zh, en } from '../src/i18n/delivery.js'

globalThis.localStorage = { getItem: () => null }
globalThis.window = { addEventListener() {} }
const { webhookChanges, webhookEvents, testWebhook } = await import('../src/api/webhooks.js')

test('editing leaves masked URL and secret untouched and preserves inactive names', () => {
  const form = { name:'  ops ', events:webhookEvents('["device.online.changed","device_online"]'),
    enabled:false, url:'', secret:'' }
  assert.deepEqual(webhookChanges(form), { name:'ops', enabled:false, events:['device.online.changed','device_online'] })
  assert.equal(webhookChanges({ ...form, clearSecret:true }).secret, '')
  assert.deepEqual(webhookEvents(null), [])
  assert.deepEqual(webhookEvents('not json'), [])
  assert.deepEqual(Object.keys(zh).sort(), Object.keys(en).sort())
})

test('only explicit delivery acknowledgement succeeds and failure details survive RFC 7807', async t => {
  let status = 200
  let response = { delivered:true, http_status:204 }
  const calls = []
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    calls.push([url, options.method, options.headers['X-Webhook-Fingerprint']])
    return Response.json(response, { status })
  })
  await assert.rejects(testWebhook(27, ''), /fingerprint/)
  assert.equal(calls.length, 0)
  assert.deepEqual(await testWebhook(27, 'abc'), response)
  assert.deepEqual(calls, [['/v1/admin/webhooks/27/test','POST','abc']])
  response = { status:'dispatched' }
  await assert.rejects(testWebhook(27, 'abc'), /acknowledgement/)
  response = { code:'WEBHOOK_DELIVERY_FAILED', result:{ delivered:false, http_status:503, reason:'http' } }
  status = 502
  assert.deepEqual(await testWebhook(27, 'abc'), response.result)
  response = { code:'WEBHOOK_CHANGED' }
  status = 409
  await assert.rejects(testWebhook(27, 'abc'), { code:'WEBHOOK_CHANGED' })
})
