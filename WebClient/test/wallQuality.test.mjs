import test from 'node:test'
import assert from 'node:assert/strict'
import { videoTargets, linkHealth, nextBudget, presets } from '../src/utils/wallQuality.js'

test('bandwidth presets shed load on congestion, restore gradually and never exceed the user ceiling', () => {
  const cap = presets.balanced.mbps
  assert.equal(nextBudget(cap, cap, 24, false), 16)
  assert.equal(nextBudget(cap, cap, 10, true), 16)
  assert.equal(nextBudget(cap, 16, 10, false), 17)
  assert.equal(nextBudget(cap, cap, 10, false), cap)
  assert.equal(nextBudget(0, 1, 28, true), 0)
  assert.equal(nextBudget(cap, 8, 28, true), 8)
})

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

test('large and mixed walls split the exact budget, exclude paused rows and cap physical pixels', () => {
  const rows = Array.from({ length: 36 }, (_, i) => ({
    id: String(i), visible: i !== 35, ready: true, focus: !i, secondary: i === 1,
    size: { width: i < 2 ? 2680 : 333, height: i < 2 ? 1600 : 191 },
  }))
  for (const mbps of [1, 2, 5, 50]) {
    const targets = videoTargets(rows, { mbps, pixelRatio: 2.5 })
    assert.equal(targets.reduce((sum, target) => sum + target.bps, 0), mbps * 1e6)
    assert.equal(targets.at(-1).bps, 0)
    assert.ok(targets[0].bps > targets[1].bps)
    assert.equal(targets[0].width, 3840)
    assert.equal(targets[1].width, 960)
    assert.equal(targets[2].width, 834)
    assert.ok(targets.every(plan => plan.height % 2 === 0 && plan.width % 2 === 0))
  }
  assert.ok(videoTargets(rows, { mbps: 20, hidden: true }).every(row => !row.enable && !row.bps))
})

test('health distinguishes idle desktops, missing heartbeats, decoder stalls and intentional pauses', () => {
  const job = { status: 'live', lastFrame: 1000 }
  assert.equal(linkHealth(job, 6000), 'live')
  assert.equal(linkHealth(job, 26000), 'unknown')
  assert.equal(linkHealth({ ...job, pinging: 1500, pong: 25000 }, 26000), 'static')
  assert.equal(linkHealth({ ...job, pinging: 1500, lastHeartbeat: 24000 }, 26000), 'unresponsive')
  assert.equal(linkHealth({ ...job, lastHeartbeat: 24000 }, 26000), 'static')
  assert.equal(linkHealth({ ...job, lastHeartbeat: 24000, undecodedSince: 2000, lastPayload: 24000 }, 26000), 'stalled')
  assert.equal(linkHealth({ ...job, lastHeartbeat: 24000, undecodedSince: 2000, lastPayload: 3000 }, 26000), 'static')
  assert.equal(linkHealth({ ...job, visible: false, lost: true }, 26000), 'paused')
  assert.equal(linkHealth({ ...job, lastCheck: 15000 }, 26000), 'unresponsive')
})
