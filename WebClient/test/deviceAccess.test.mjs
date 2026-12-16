import test from 'node:test'
import assert from 'node:assert/strict'
import { secureEndpoint, accessEndpoint, sessionTicket } from '../src/api/deviceAccess.js'

test('security passwords require a protected endpoint and explicit capability confirmation', async t => {
  for (const server of ['ws://example.org','wss://user:password@example.org','wss://example.org/?secret=x']) {
    assert.equal(secureEndpoint(server),false)
    assert.throws(() => accessEndpoint(server,'A'))
  }
  assert.ok(secureEndpoint('ws://127.0.0.1'))
  const api = accessEndpoint('wss://example.invalid','A')
  const request = t.mock.method(globalThis,'fetch', async () => Response.json({}, {status:404}))
  await assert.rejects(api.password('fixture','view'), /PASSWORD_UNAVAILABLE/)
  assert.equal(request.mock.callCount(),1)
  assert.equal(request.mock.calls[0].arguments[1].body,undefined)
  assert.throws(() => sessionTicket({ signal_token:'ticket',session_code:'fixture' },'view'))
})
