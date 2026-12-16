import test from 'node:test'
import assert from 'node:assert/strict'
import { SessionRole } from '../js/protocol/session-role.js'
import { DataChannelHandler } from '../js/protocol/datachannel-handler.js'
test('file-only role needs acknowledgement and cannot request control', async () => {
  const role = new SessionRole('file', assert.fail, undefined, true)
  role.discover('qd-session-role')
  assert.equal(role.canTransfer, false)
  role.accept({ type: 'qd-session-role', data: 'file' })
  assert.equal(role.canTransfer, true)
  assert.equal(role.canControl, false)
  assert.equal(await role.request('control'), false)
})
test('view-only role blocks control, clipboard, extensions and file transports', () => {
  const dc = new DataChannelHandler()
  dc.roles = new SessionRole('view', assert.fail)
  dc.roles.discover('legacy')
  dc._eventReady = dc._controlReady = true
  dc.eventChannel = dc.controlChannel = { send: assert.fail }
  dc.sendMouseEvent({ x: 5 })
  dc.sendKeyEvent({ pressed: true })
  dc.sendTextEvent('secret')
  dc.sendClientResolution({ widthPixels: 1 })
  assert.equal(dc.sendExtensionMessage('qd-skill-bridge', '{}'), false)
  assert.equal(dc.sendClipboardEvent({}), false)
  assert.equal(dc.startFileDownload(), null)
  assert.equal(dc.startFileUpload({}), null)
})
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
