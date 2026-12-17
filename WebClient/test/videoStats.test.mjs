import assert from 'node:assert/strict'
import test from 'node:test'
import { JSDOM } from 'jsdom'
import { t } from '../js/i18n.js'
import { VideoStats } from '../js/ui/video-stats.js'

const { window } = new JSDOM('<div id="overlay"></div>', { url: 'https://stats.invalid/' })
Object.defineProperty(globalThis, 'localStorage', { value: window.localStorage })

function report(timestamp, framesDecoded, bytesReceived, ssrc = 1) {
  return new Map([
    ['video', { id: 'video', type: 'inbound-rtp', kind: 'video', timestamp, ssrc,
      framesDecoded, bytesReceived, packetsReceived: framesDecoded }],
    ['pair', { type: 'candidate-pair', state: 'succeeded' }],
  ])
}

test('rates need two matching reports, retain zero and reset on missing data', async () => {
  const overlay = window.document.querySelector('#overlay')
  let reports = report(1000, 100, 1000)
  const stats = new VideoStats(overlay, { getStats: async () => reports })
  const value = key => [...overlay.querySelectorAll('.stats-row')]
    .find(row => row.querySelector('.stats-label').textContent === t('stats.' + key))
    .querySelector('.stats-value').textContent
  await stats._update()
  for (const key of ['fps', 'bitrate', 'packetRate', 'rtt', 'jitter', 'packetsLost', 'framesDropped']) {
    assert.equal(value(key), '—')
  }
  reports = report(2000, 130, 126000)
  reports.get('pair').currentRoundTripTime = 0.042
  await stats._update()
  assert.equal(value('fps'), '30 fps')
  assert.equal(value('bitrate'), '1.0 Mbps')
  assert.equal(value('rtt'), '42 ms')
  reports = report(3000, 130, 126000)
  await stats._update()
  assert.equal(value('fps'), '0 fps')
  assert.equal(value('bitrate'), '0 kbps')
  assert.equal(value('packetRate'), '0 /s')
  assert.equal(value('rtt'), '—')
  for (reports of [report(4000, 2, 100), report(5000, 5, 200, 2), report(5000, 5, 200, 2),
    report(6000, undefined, undefined, 2), report(7000, 8, 300, 2), new Map()]) {
    await stats._update()
    assert.equal(value('fps'), '—')
    assert.equal(value('bitrate'), '—')
  }
})

test('late samples from a replaced peer cannot restore stale metrics', async () => {
  const old = Promise.withResolvers()
  const stats = new VideoStats(window.document.createElement('div'), { getStats: () => old.promise })
  const pending = stats._update()
  stats.setPeerConnection({ getStats: async () => report(2000, 5, 20) })
  await stats._update()
  old.resolve(report(1000, 1, 10))
  await pending
  assert.equal(stats.getCurrentStats().video.framesDecoded, 5)
  stats.pc.getStats = async () => { throw new Error('closed') }
  await stats._update()
  assert.equal(stats.getCurrentStats().video.framesDecoded, undefined)
})
