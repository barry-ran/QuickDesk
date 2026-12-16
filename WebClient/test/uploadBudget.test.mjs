import test from 'node:test'
import assert from 'node:assert/strict'
import { uploadDelay } from '../js/protocol/datachannel-handler.js'
test('file pacing gives way to weak media links then recovers in steps', () => {
  assert.equal(uploadDelay({ availableOutgoingBitrate: 1e6 }), 140)
  assert.equal(uploadDelay({ currentRoundTripTime: .18 }), 50)
  assert.equal(uploadDelay({ currentRoundTripTime: .32 }), 140)
  assert.equal(uploadDelay({ currentRoundTripTime: .04 }, 140), 115)
  assert.equal(uploadDelay({ currentRoundTripTime: .04 }, 10), 0)
  assert.equal(uploadDelay(undefined), 0)
})
