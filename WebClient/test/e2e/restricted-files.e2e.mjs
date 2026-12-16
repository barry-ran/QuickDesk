import assert from 'node:assert/strict'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'
import { createServer } from 'vite'

// Only replace the peer and its picker. Actual remote.html, role negotiation,
// browser listing, transfer dispatch and protobuf codecs run in Chromium.
class HostFixture extends EventTarget {
  async connect() {
    const { encodeControlMessage, decodeControlMessage } = await import('/js/protocol/protobuf-messages.js')
    const record = window.fixture = { packets: [], writes: [], requests: [], controls: [] }
    const text = (tag, value) => [tag, value.length, ...new TextEncoder().encode(value)]
    const item = (id, name, directory) => {
      const body = [...text(10, id.repeat(32)), ...text(18, name), 24, +directory, 32, 3]
      return [42, body.length, ...body]
    }
    const host = (label, channel, data) => {
      if (label === 'quickdesk-file-browser') {
        record.requests.push([...data])
        const root = !data[3]
        const entries = root ? item('a', 'Drive C', true) : [
          ...item('c', 'photo.png', false), ...item('d', 'Projects', true),
        ]
        channel.reply([8, data[1], ...text(18, root ? '' : 'b'.repeat(32)),
          ...text(26, root ? '' : 'Drive C'), ...entries, 48, 1])
      } else if (label.startsWith('quickdesk-file-transfer-')) {
        record.packets.push([...data])
        if (data[0] === 42) {
          const metadata = [...text(10, 'data'), 16, 3]
          channel.reply([10, metadata.length, ...metadata])
          channel.reply([18, 5, 10, 3, 1, 2, 3])
          channel.reply([26, 0])
        } else if (data[0] === 26) channel.reply([34, 0])
      }
    }
    this.pc = { connectionState: 'connected', close() {},
      createDataChannel(label) {
        const channel = {
          label, readyState: 'connecting', bufferedAmount: 0,
          send(data) { host(label, this, new Uint8Array(data)) },
          reply(data) { queueMicrotask(() => this.onmessage({ data: Uint8Array.from(data).buffer })) },
          close() { this.readyState = 'closed'; this.onclose?.() },
        }
        queueMicrotask(() => { channel.readyState = 'open'; channel.onopen?.() })
        return channel
      },
    }
    const channel = {
      label: 'control', readyState: 'open',
      send(data) { record.controls.push(decodeControlMessage(new Uint8Array(data))) },
      reply(message) { this.onmessage({ data: encodeControlMessage(message).buffer }) },
    }
    this.dispatchEvent(new CustomEvent('datachannel', { detail: { channel } }))
    channel.onopen()
    const legacyPicker = location.search.includes('legacyPicker')
    channel.reply({ capabilities: { capabilities: 'fileTransfer qd-session-role' +
      (legacyPicker ? '' : ' quickdeskFileBrowserV1 qd-folder-archive') } })
    channel.reply({ extensionMessage: { type: 'qd-session-role', data: 'file' } })
    window.showSaveFilePicker = async opts => ({
      async createWritable() {
        return { async write(bytes) { record.writes.push([opts.suggestedName, [...new Uint8Array(bytes)]]) },
          async close() {}, async abort() {} }
      },
    })
  }
}

test('files-only native UI browses, sends a chosen file, saves files or ZIPs and retains older picker support', async t => {
  const server = await createServer({
    root: fileURLToPath(new URL('../../', import.meta.url)),
    server: { host: '127.0.0.1', port: 0, hmr: false },
  })
  await server.listen()
  t.after(() => server.close())
  const base = server.resolvedUrls.local[0]
  const executablePath = process.env.QD_BROWSER_EXECUTABLE || process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
  const browser = await chromium.launch({ headless: true, executablePath })
  t.after(() => browser.close())
  const page = await browser.newPage({ viewport: { width: 1100, height: 780 } })
  page.setDefaultTimeout(13000)
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  await page.route('**/*', route => {
    const url = new URL(route.request().url())
    if (url.origin !== new URL(base).origin) return route.abort()
    if (url.pathname === '/v1/ice-config') return route.fulfill({ json: { ice_servers: [] } })
    if (url.pathname === '/js/protocol/session.js') return route.fulfill({
      contentType: 'text/javascript', body: 'export const SessionState = {}; export const Session = ' + HostFixture.toString(),
    })
    return route.continue()
  })
  await page.addInitScript(() => {
    localStorage.setItem('quickdesk_lang', 'en-US')
    sessionStorage.setItem('quickdesk_remote_handoff__fixture', JSON.stringify({
      device_id: '123', access_code: 'test', role: 'file',
    }))
  })
  const url = base + 'remote.html?device=123&st=fixture&server=' + encodeURIComponent(base.replace('http:', 'ws:'))
  await page.goto(url)
  const files = page.locator('#restrictedFiles')
  await files.getByText('Drive C', { exact: false }).click()
  await files.getByText('photo.png').waitFor()
  assert.equal(await page.locator('#videoContainer').isVisible(), false)
  assert.equal(await page.evaluate(() => remoteDesktopApp.skillBridge), null)
  assert.equal(await page.evaluate(() => fixture.controls.some(p => p.extensionMessage?.type === 'qd-skill-bridge')), false)
  assert.ok(await page.evaluate(() => fixture.controls[0].capabilities.capabilities.includes('quickdeskFileBrowserV1')))
  const picker = page.waitForEvent('filechooser')
  await files.getByRole('button', { name: 'Upload here' }).click()
  await (await picker).setFiles({ name: 'upload.txt', mimeType: 'text/plain', buffer: Buffer.from('sample') })
  await page.waitForFunction(() => fixture.packets.some(p => p[0] === 26))
  await files.getByRole('button', { name: 'Download', exact: true }).click()
  await files.getByRole('button', { name: 'Download ZIP' }).click()
  await page.waitForFunction(() => fixture.writes.length === 2)
  const state = await page.evaluate(() => fixture)
  assert.deepEqual(state.writes, [['photo.png', [1,2,3]], ['Projects.zip', [1,2,3]]])
  assert.equal(Buffer.from(state.packets[0]).subarray(-32).toString(), 'b'.repeat(32))
  const requests = state.packets.filter(p => p[0] === 42).map(p => Buffer.from(p).subarray(4).toString())
  assert.deepEqual(requests, ['c'.repeat(32), 'qd-folder:' + 'd'.repeat(32)])
  await page.goto(url + '&legacyPicker=1')
  await page.locator('#fileOnlyUpload').waitFor()
  assert.equal(await files.isVisible(), false)
  assert.equal(await page.locator('#fileOnlyDownload').isVisible(), true)
  assert.deepEqual(errors, [])
})
