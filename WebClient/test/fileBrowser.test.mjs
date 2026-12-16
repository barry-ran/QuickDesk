import test from 'node:test'
import assert from 'node:assert/strict'
import { setImmediate as flush } from 'node:timers/promises'
import { DataChannelHandler } from '../js/protocol/datachannel-handler.js'
import { SessionRole } from '../js/protocol/session-role.js'

const A = 'a'.repeat(32), B = 'b'.repeat(32), C = 'c'.repeat(32), D = 'd'.repeat(32)
const text = (tag, value) => [tag, value.length, ...new TextEncoder().encode(value)]
function entry(id, name, folder) {
  const data = [...text(10, id), ...text(18, name), 24, +folder, 32, 3]
  return [42, data.length, ...data]
}
function chunk(number, id, children, last = true) {
  return Uint8Array.of(8, number, ...text(18, id), ...text(26, id ? 'C:' : ''), ...children.flat(), 48, +last)
}
function setup(t, archive = true) {
  const dc = new DataChannelHandler()
  const channels = []
  dc.roles = new SessionRole('file', assert.fail, undefined, true)
  dc.roles.discover('qd-session-role')
  dc.roles.accept({ type: 'qd-session-role', data: 'file' })
  dc.setPeerConnection({
    connectionState: 'connected',
    createDataChannel(label) {
      const ch = {
        label, readyState: 'connecting', sent: [], bufferedAmount: 0,
        open() { this.readyState = 'open'; return this.onopen() },
        reply(bytes) { return this.onmessage({ data: bytes.buffer }) },
        send(buffer) { this.sent.push([...new Uint8Array(buffer)]) },
        close() { this.readyState = 'closed'; this.onclose?.() },
      }
      channels.push(ch)
      return ch
    },
  })
  dc._onHostCapabilities('fileTransfer quickdeskFileBrowserV1' + (archive ? ' qd-folder-archive' : ''))
  t.after(() => dc.destroy())
  return { dc, channels, browser: dc.fileBrowser }
}

async function list(t, archive) {
  const session = setup(t, archive)
  const { dc, browser, channels } = session
  assert.equal(dc.sendExtensionMessage('qd-skill-bridge', 'blocked'), false)
  const drives = browser.list()
  const channel = channels[0]
  assert.equal(channel.label, 'quickdesk-file-browser')
  channel.open()
  assert.deepEqual(channel.sent[0], [8, 1, 18, 0])
  channel.reply(chunk(1, '', [entry(A, 'C:/', true)]))
  const drive = (await drives).entries[0]
  assert.equal(dc.startFileDownload(null, drive), null, 'root drives cannot be archived')
  const directory = browser.list(drive)
  assert.deepEqual(channel.sent[1], [8, 2, ...text(18, A)])
  channel.reply(chunk(1, '', []))
  channel.reply(chunk(2, B, [entry(C, 'file.txt', false)], false))
  assert.equal(browser.current, null)
  channel.reply(chunk(2, B, [entry(D, 'work', true)]))
  const folder = await directory
  assert.equal(folder.directory.id, B, 'host issued fresh ids after navigation')
  assert.equal(folder.entries.length, 2)
  await assert.rejects(browser.list(drive))
  await assert.rejects(browser.list({ id: D, isDirectory: true }))
  return { ...session, folder }
}

test('file-only native browse sends host selections, never arbitrary paths or stale tokens', async t => {
  const { dc, browser, channels, folder } = await list(t)
  const file = new File(['abc'], 'one.txt')
  assert.equal(dc.startFileUpload(file, { id: B }), null)
  assert.equal(dc.startFileDownload(null, { id: C }), null)
  assert.ok(dc.startFileUpload(file, folder.directory))
  const upload = channels.at(-1)
  assert.match(upload.label, /^quickdesk-file-transfer-/)
  upload.open()
  await flush()
  const metadata = [...text(10, 'one.txt'), 16, 3, ...text(26, B)]
  assert.deepEqual(upload.sent[0], [10, metadata.length, ...metadata])
  await assert.rejects(browser.list(folder.directory))
  upload.reply(Uint8Array.of(34,0))
  for (const [item, id] of [[folder.entries[0], C], [folder.entries[1], 'qd-folder:' + D]]) {
    const task = dc.startFileDownload(null, item)
    assert.ok(task)
    const download = channels.at(-1)
    assert.match(download.label, /^quickdesk-file-transfer-/)
    await download.open()
    assert.deepEqual(download.sent[0], [42, id.length + 2, ...text(10, id)])
    dc.cancelFileDownload(task)
  }
  const refresh = browser.list(folder.directory)
  channels[0].reply(chunk(3, B, [entry(C, 'file.txt', false)]))
  await refresh
  assert.equal(dc.startFileDownload(null, folder.entries[0]), null)
  assert.equal(dc.startFileUpload(file, folder.directory), null)
  dc.closeFileTransfers()
  assert.equal(browser.current, null)
  assert.equal(channels[0].readyState, 'closed')
})

test('folder transfers require negotiation and legacy picker channels still work', async t => {
  const { dc, channels, folder } = await list(t, false)
  assert.equal(dc.startFileDownload(null, folder.entries[1]), null)
  const id = dc.startFileDownload()
  assert.ok(id)
  const ch = channels.at(-1)
  assert.equal(ch.label, 'filetransfer-' + id)
  await ch.open()
  assert.deepEqual(ch.sent[0], [42,0])
  dc.cancelFileDownload(id)
  dc.roles.close()
  await assert.rejects(dc.fileBrowser.list())
  assert.equal(dc.startFileDownload(null, folder.entries[0]), null)
})

test('oversized or malformed chunks fail closed without publishing a partial directory', async t => {
  for (const bytes of [new Uint8Array(8193), chunk(1, '', [entry('C:/x', 'unknown', true)]),
    chunk(1, '', [entry(A, 'C:/', true), entry(A, 'duplicate', true)]), chunk(1, '', [], false)]) {
    const { channels, browser } = setup(t)
    const result = browser.list()
    channels[0].open()
    channels[0].reply(bytes)
    await assert.rejects(result)
    assert.equal(browser.current, null)
    assert.equal(channels[0].readyState, 'closed')
  }
})
