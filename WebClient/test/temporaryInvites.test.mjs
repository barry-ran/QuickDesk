import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openRemoteSession } from '../src/utils/remoteLauncher.js'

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
