import assert from 'node:assert/strict'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
import { createServer } from 'vite'

// Only signaling and the remote peer are fixtures. The real Vue page,
// wallPreview, binary protobuf codecs, RTC DataChannel, RTP encoder, receiver
// and decoder run in Chromium. This does not test the native C++ capturer.
async function installLoopback() {
  const { Session } = await import('/js/protocol/session.js')
  const { decodeControlMessage, encodeControlMessage } = await import('/js/protocol/protobuf-messages.js')
  const { authState } = await import('/src/store/auth.js')
  localStorage.setItem('quickdesk_user_info', JSON.stringify({ id: 7 }))
  localStorage.setItem('quickdesk_user_access_token', 'fixture')
  authState.userInfo = { id: 7, username: 'Loopback' }
  authState.isLoggedIn = true
  Session.prototype.connect = async function () {
    if (window.loopback) throw new Error('Unexpected second preview session')
    const receiver = this.pc = new RTCPeerConnection({ iceServers: [] })
    const host = new RTCPeerConnection({ iceServers: [] })
    const state = window.loopback = {
      receiver, host, controls: [], errors: [], replies: 0, probes: 0, ticks: 0, enabled: true,
    }
    const canvas = document.createElement('canvas')
    canvas.width = 640
    canvas.height = 360
    const ctx = canvas.getContext('2d')
    function paint() {
      const tick = ++state.ticks
      ctx.fillStyle = '#152134'
      ctx.fillRect(0, 0, 640, 360)
      ctx.fillStyle = '#50d7b8'
      for (let i = 0; i < 32; i++) ctx.fillRect(i * 20, 360, 16, -100 - Math.sin(i + tick * .3) * 65)
      ctx.font = '40px sans-serif'
      ctx.fillText('LOCAL  ' + tick, 30, 90)
    }
    paint()
    const painting = setInterval(paint, 65)
    const video = canvas.captureStream(15)
    const track = video.getVideoTracks()[0]
    const sender = host.addTrack(track, video)
    const channel = host.createDataChannel('control')
    channel.binaryType = 'arraybuffer'
    const send = packet => channel.send(encodeControlMessage(packet))
    let probe
    channel.onopen = () => {
      send({ capabilities: { capabilities: 'qd-wall-preview' } })
      // Independent test probes keep measuring the channel when the client
      // intentionally suspends its own preview pings on hidden pages.
      let sequence = 0
      probe = setInterval(() => {
        if (channel.readyState === 'open') send({ extensionMessage: { type: 'loopback-probe', data: String(++sequence) } })
      }, 500)
    }
    let changes = Promise.resolve()
    channel.onmessage = event => {
      const message = decodeControlMessage(new Uint8Array(event.data))
      if (message.extensionMessage?.type === 'qd-wall-ping') {
        send({ extensionMessage: { type: 'qd-wall-pong', data: message.extensionMessage.data } })
      }
      if (!message.videoControl) return
      const packet = message.videoControl
      changes = changes.then(async () => {
        // Model sender-side video pause while keeping the negotiated RTP
        // transceiver, canvas source, data channel and both peers alive.
        if (packet.enable !== state.enabled) await sender.replaceTrack(packet.enable ? track : null)
        state.enabled = packet.enable
        state.controls.push(packet)
      }).catch(error => state.errors.push(error.message))
    }
    receiver.ondatachannel = ({ channel }) => {
      this.dispatchEvent(new CustomEvent('datachannel', { detail: { channel } }))
      channel.addEventListener('message', ({ data }) => {
        const ext = decodeControlMessage(new Uint8Array(data)).extensionMessage
        if (ext?.type === 'qd-wall-pong') state.replies++
        if (ext?.type === 'loopback-probe') state.probes++
      })
    }
    receiver.ontrack = event => {
      this.dispatchEvent(new CustomEvent('track', { detail: { track: event.track, streams: event.streams } }))
    }
    // Only exchange locally gathered host candidates between the two peers.
    // No signaling server, external ICE server, display or camera is used.
    async function negotiate(from, to, description) {
      const gathered = new Promise(resolve => {
        from.onicecandidate = ({ candidate }) => { if (!candidate) resolve() }
      })
      await from.setLocalDescription(description)
      await gathered
      await to.setRemoteDescription(from.localDescription)
    }
    state.close = () => {
      clearInterval(probe)
      clearInterval(painting)
      track.stop()
      host.close()
      receiver.close()
    }
    await negotiate(host, receiver, await host.createOffer())
    await negotiate(receiver, host, await receiver.createAnswer())
  }
}

async function sampleWindow(page, duration) {
  return page.evaluate(async milliseconds => {
    const state = window.loopback
    async function sample() {
      const reports = await state.receiver.getStats()
      const values = [...reports.values()]
      const inbound = values.find(row => row.type === 'inbound-rtp' && row.kind === 'video')
      const pair = values.find(row => row.type === 'candidate-pair' && row.state === 'succeeded' && row.nominated)
      if (!inbound || !pair) throw new Error('RTP or selected ICE pair unavailable')
      return {
        ms: performance.now(), bytesReceived: inbound.bytesReceived, framesDecoded: inbound.framesDecoded,
        probes: state.probes, pongs: state.replies, sourceFrames: state.ticks,
        iceResponses: pair.responsesReceived ?? 0,
        codec: reports.get(inbound.codecId)?.mimeType, ssrc: inbound.ssrc,
      }
    }
    const a = await sample()
    await new Promise(resolve => setTimeout(resolve, milliseconds))
    const b = await sample()
    if (state.receiver.connectionState !== 'connected' || state.host.connectionState !== 'connected' || a.ssrc !== b.ssrc)
      throw new Error('Peer disconnected or RTP source changed during sampling')
    const delta = { codec: b.codec }
    for (const field of ['ms', 'bytesReceived', 'framesDecoded', 'probes', 'pongs', 'sourceFrames', 'iceResponses']) {
      delta[field] = Math.round(b[field] - a[field])
    }
    return delta
  }, duration)
}

test('real WebRTC loopback stops video on page change and resumes on the same control channel',
  { timeout: 90_000 }, async t => {
    const server = await createServer({
      root: fileURLToPath(new URL('../../', import.meta.url)),
      server: { host: '127.0.0.1', port: 0, hmr: false },
    })
    t.after(() => server.close())
    await server.listen()
    const base = server.resolvedUrls.local[0]
    const executablePath = process.env.QD_BROWSER_EXECUTABLE || process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
    const browser = await chromium.launch({ headless: true, executablePath })
    const page = await browser.newPage({ viewport: { width: 1200, height: 740 } })
    t.after(async () => {
      await page.evaluate(() => window.loopback?.close()).catch(() => {})
      await browser.close()
    })
    page.setDefaultTimeout(20_000)
    const errors = []
    page.on('pageerror', e => errors.push(e.message))
    await page.addInitScript(() => {
      localStorage.setItem('quickdesk_signaling_url', location.origin.replace('http:', 'ws:'))
      localStorage.setItem('quickdesk_lang', 'en-US')
    })
    await page.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin !== new URL(base).origin) return route.abort()
      const fixtures = {
        '/v1/features': {},
        '/v1/me/devices': { items: ['A', 'B'].map(id => ({
          device_id: id, device_name: 'Loopback ' + id, online: id === 'A', logged_in: true,
        })) },
        '/v1/me/favorites': { items: [] },
        '/v1/devices/A/access/capabilities': { version: 2, online: true, host_supported: true },
        '/v1/me/devices/A/access/connect': { signal_token: 'local', session_code: 'QDI1-' + 'a'.repeat(26), invite_role: 'control' },
        '/v1/ice-config': { ice_servers: [] },
      }
      if (url.pathname in fixtures) return route.fulfill({ json: fixtures[url.pathname] })
      return url.pathname.startsWith('/v1/') ? route.abort() : route.continue()
    })
    await page.goto(base + '#/wall')
    await page.getByText('Sign in to add').waitFor()
    await page.evaluate(installLoopback)
    await page.getByTestId('wall-add').click()
    await page.locator('.wall-picker input[value=A]').check()
    await page.locator('.wall-picker input[value=B]').check()
    await page.getByTestId('wall-submit').click()
    await page.getByTestId('wall-grid').selectOption('1')
    await page.getByTestId('wall-start').click()
    const video = page.locator('.wall-tile[data-device="A"][data-state="live"] video')
    await video.waitFor()
    await page.waitForFunction(() => loopback.replies > 0 && loopback.controls.some(p => p.enable && p.targetFramerate))
    const before = await sampleWindow(page, 3500)
    await page.getByTestId('wall-next').click()
    await page.waitForFunction(() => !loopback.enabled)
    const pause = await page.evaluate(() => loopback.controls.at(-1))
    assert.deepEqual(pause, { enable: false })
    // Drain already sent RTP packets and the receive-side jitter buffer.
    await page.waitForTimeout(1000)
    const paused = await sampleWindow(page, 3500)
    const replies = await page.evaluate(() => loopback.replies)
    await page.getByTestId('wall-prev').click()
    await video.waitFor()
    await page.waitForFunction(previous => loopback.enabled && loopback.replies > previous, replies)
    const resume = await page.evaluate(() => loopback.controls.at(-1))
    assert.ok(resume.enable && resume.targetFramerate > 0 && resume.previewMaxWidth > 0 && resume.previewMaxHeight > 0)
    const after = await sampleWindow(page, 3500)
    t.diagnostic(JSON.stringify({ before, paused, after }))
    for (const active of [before, after]) {
      assert.ok(active.bytesReceived > 0 && active.framesDecoded >= 3 && active.pongs >= 1)
    }
    assert.equal(paused.framesDecoded, 0)
    assert.equal(paused.bytesReceived, 0)
    assert.ok(paused.sourceFrames >= 3 && paused.probes > 0)
    assert.deepEqual(await page.evaluate(() => loopback.errors), [])
    assert.deepEqual(errors, [])
    await page.getByTestId('wall-stop').click()
  })
