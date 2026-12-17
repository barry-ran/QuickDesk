import { test } from 'node:test'
import assert from 'node:assert/strict'
import { onRemoteFailure, openRemoteSession } from '../src/utils/remoteLauncher.js'

test('仅接受同源远控窗口对应设备的一次离线通知', () => {
  const serverUrl = 'wss://fixture.invalid'
  const origin = 'https://web.invalid'
  const source = {}
  globalThis.localStorage = { getItem: key => key === 'quickdesk_signaling_url' ? serverUrl : null }
  globalThis.sessionStorage = { setItem() {}, removeItem() {} }
  globalThis.window = { open: () => source, location: { origin } }
  const reports = []
  assert.ok(openRemoteSession({
    deviceId: 'A', signalToken: 'token', accessCode: 'fixture', separateWindow: true,
    report: code => reports.push(code),
  }))
  const data = { type: 'quickdesk-host-offline', deviceId: 'A', serverUrl }
  onRemoteFailure({ origin: 'https://other.invalid', source, data })
  onRemoteFailure({ origin, source: {}, data })
  onRemoteFailure({ origin, source, data: { ...data, deviceId: 'B' } })
  onRemoteFailure({ origin, source, data: { ...data, serverUrl: 'wss://other.invalid' } })
  assert.deepEqual(reports, [])
  onRemoteFailure({ origin, source, data })
  onRemoteFailure({ origin, source, data })
  assert.deepEqual(reports, ['HOST_OFFLINE'])
})

test('temporary handoffs are role constrained, one-shot, and never put codes in the URL', () => {
  const storage = new Map(), result = []
  globalThis.localStorage = { getItem: () => null }
  globalThis.sessionStorage = { setItem: (k,v) => storage.set(k,v), removeItem: k => storage.delete(k) }
  globalThis.window = { open: url => result.push([url, JSON.parse([...storage.values()][0])]) }
  const request = { deviceId: 'A', signalToken: 'token', accessCode: 'QDI1-' + 'a'.repeat(26) }
  assert.equal(openRemoteSession(request), false)
  for (const inviteRole of ['view','file','control']) {
    assert.ok(openRemoteSession({ ...request, inviteRole }))
    const [url, entry] = result.at(-1)
    assert.equal(entry.role, inviteRole)
    assert.ok(entry.invitation)
    assert.ok(!url.includes('QDI1'))
    assert.equal(storage.size, 0)
  }
})
