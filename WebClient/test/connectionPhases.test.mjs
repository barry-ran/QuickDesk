import { test } from 'node:test'
import assert from 'node:assert/strict'
import { ConnectionPhases } from '../js/protocol/connection-phases.js'
test('stage timeline is relative, deduplicated and never accepts server details as labels', () => {
  let now = 150
  const timeline = new ConnectionPhases(() => now)
  timeline.mark('CONNECTING')
  timeline.mark('private data')
  timeline.mark('CONNECTING')
  now = 517
  timeline.mark('FIRST_FRAME')
  assert.equal(timeline.summary(String), 'CONNECTING · 0 ms\nFIRST_FRAME · 367 ms')
})
