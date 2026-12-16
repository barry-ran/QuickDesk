import test from 'node:test'
import assert from 'node:assert/strict'
import { videoTargets } from '../src/utils/wallQuality.js'

test('the main display gets priority, off-page streams pause only after the first frame', () => {
  const rows = [
    { id: 'main', focus: true, visible: true, size: { width: 1450, height: 900 } },
    { id: 'rail', secondary: true, visible: true },
    { id: 'off', visible: false, ready: true },
    { id: 'joining', visible: false, ready: false },
  ]
  const plans = videoTargets(rows, { mbps: 10, fps: 0 })
  assert.equal(plans[0].fps, 24)
  assert.equal(plans[1].fps, 3)
  assert.ok(plans[0].bps > plans[1].bps)
  assert.equal(plans[2].enable, false)
  assert.equal(plans[2].bps, 0)
  assert.equal(plans[3].enable, true)
  assert.ok(Math.abs(plans.reduce((sum, row) => sum + row.bps, 0) - 10e6) < 2)
})

test('quality follows the video rectangle and honors explicit FPS and unlimited bandwidth', () => {
  const rows = [
    { id: 'a', visible: true, size: { width: 210, height: 110 } },
    { id: 'b', visible: true, size: { width: 850, height: 560 } },
  ]
  const [small, large] = videoTargets(rows, { mbps: 5, fps: 0 })
  assert.ok(large.fps > small.fps && large.bps > small.bps)
  assert.ok(videoTargets(rows, { mbps: 0, fps: 15 }).every(p => p.fps === 15 && !p.bps))
})
