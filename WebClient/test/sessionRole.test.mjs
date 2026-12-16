import test from 'node:test'
import assert from 'node:assert/strict'
import { SessionRole } from '../js/protocol/session-role.js'
test('role grants require host confirmation and a late grant cannot restore input after a downgrade', async () => {
  const calls = []
  const role = new SessionRole('preview', (type, data) => calls.push([type, data]))
  role.discover('qd-session-role')
  const reply = data => role.accept({ type: 'qd-session-role', data })
  reply('preview')
  const grant = role.request('control')
  assert.equal(role.canControl, false)
  reply('control')
  assert.equal(await grant, true)
  assert.ok(role.canControl && role.canTransfer)
  const downgrade = role.request('view')
  reply('control')
  assert.equal(role.canControl, false)
  reply('view')
  assert.equal(await downgrade, true)
  assert.equal(role.canTransfer, false)
  const retry = role.request('control')
  reply('denied')
  assert.equal(await retry, false)
  assert.equal(role.canControl, false)
  assert.equal(calls.length, 3)
  role.close()
})
test('strict roles cannot elevate or fall back on unsupported servers', async () => {
  const role = new SessionRole('view', assert.fail, undefined, true)
  role.discover('legacy')
  assert.equal(role.active, 'denied')
  assert.equal(await role.request('control'), false)
})
