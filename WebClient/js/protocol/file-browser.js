// Native FileBrowserListRequest / FileBrowserListResult. The host discards
// its opaque IDs on each successful navigation, even when merely refreshing.
export const browserCapability = 'quickdeskFileBrowserV1'
export const folderCapability = 'qd-folder-archive'
export const selectedTransferPrefix = 'quickdesk-file-transfer-'
const decoder = new TextDecoder('utf-8', { fatal: true })

function check(value) {
  if (!value) throw new Error('Invalid file browser reply')
}
function text(field) {
  check(field.wire === 2 && field.value.length <= 1024)
  return decoder.decode(field.value)
}
function integer(field) {
  check(field.wire === 0)
  return field.value
}
function token(field) {
  const value = text(field)
  check(!value || (/^[A-Fa-f0-9]{32}$/.test(value) && !/^0+$/.test(value)))
  return value
}
function entry(fields) {
  const item = { id: '', name: '', isDirectory: false, size: 0 }
  for (const field of fields) {
    if (field.number === 1) item.id = token(field)
    if (field.number === 2) item.name = text(field)
    if (field.number === 3) item.isDirectory = !!integer(field)
    if (field.number === 4) item.size = integer(field)
  }
  check(item.id && item.name && !item.name.includes('\0'))
  return Object.freeze(item)
}

export class FileBrowserChannel {
  constructor(dc, timeout = 10000) {
    this.dc = dc
    this.timeout = timeout
    this.sequence = 0
    this.current = null
    this.pending = null
    this.channel = null
  }

  get allowed() {
    return this.dc.roles?.active === 'file' && this.dc.supportsFileBrowser &&
      this.dc.supportsFileTransfer && !this.dc._fileTransfersClosed && !!this.dc._pc
  }

  canUpload(folder) {
    return !!(this.allowed && folder?.id && this.current?.directory === folder)
  }
  canDownload(item) {
    return !!(this.allowed && this.current?.directory.id && this.current.entries.includes(item) &&
      (!item.isDirectory || this.dc.supportsFolderArchive))
  }

  async list(folder = null) {
    if (!this.allowed || this.pending || this.dc.selectedTransferBusy) throw new Error('Browser unavailable')
    const current = this.current
    if (folder !== null && !(current && (folder === current.parent || folder === current.directory ||
        (folder?.isDirectory && current.entries.includes(folder))))) throw new Error('Stale folder selection')
    const id = folder?.id || ''
    const request = ++this.sequence
    const name = new TextEncoder().encode(id)
    const data = Uint8Array.of(8, ...this.dc._encodeVarint(request), 18, name.length, ...name)
    this.current = null
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => this.close(), this.timeout)
      this.pending = { request, root: !id, resolve, reject, timer, entries: [], ids: new Set() }
      try {
        if (!this.channel) {
          const channel = this.channel = this.dc._pc.createDataChannel('quickdesk-file-browser', { ordered: true })
          channel.binaryType = 'arraybuffer'
          channel.onopen = () => { if (this.channel === channel) this.send(data) }
          channel.onmessage = event => {
            if (this.channel !== channel || !this.pending) return
            try { this.receive(new Uint8Array(event.data)) } catch { this.close() }
          }
          channel.onclose = channel.onerror = () => { if (this.channel === channel) this.close() }
        }
        if (this.channel.readyState === 'open') this.send(data)
      } catch { this.close() }
    })
  }

  send(data) {
    if (!this.allowed || !this.pending) return this.close()
    if (this.pending.sent) return
    this.pending.sent = true
    try { this.channel.send(data.buffer) } catch { this.close() }
  }

  receive(bytes) {
    check(this.allowed && bytes.length <= 8192)
    const chunk = { id: '', parent: '', name: '', entries: [] }
    for (const field of this.dc._readProtoFields(bytes)) {
      switch (field.number) {
        case 1: chunk.request = integer(field); break
        case 2: chunk.id = token(field); break
        case 3: chunk.name = text(field); break
        case 4: chunk.parent = token(field); break
        case 5:
          check(field.wire === 2)
          chunk.entries.push(entry(this.dc._readProtoFields(field.value)))
          break
        case 6: chunk.last = !!integer(field); break
        case 7: chunk.truncated = !!integer(field); break
        case 8: chunk.error = integer(field); break
      }
    }
    const request = this.pending
    check(chunk.request)
    if (chunk.request !== request.request) return
    if (chunk.error !== undefined) {
      check(chunk.last && !chunk.entries.length && !request.entries.length)
      this.pending = null
      clearTimeout(request.timer)
      request.reject(new Error('Host refused directory request'))
      return
    }
    check(request.root === !chunk.id && (!request.root || !chunk.parent))
    check(chunk.last || chunk.entries.length)
    check(request.entries.length + chunk.entries.length <= 1024)
    const header = JSON.stringify([chunk.id, chunk.parent, chunk.name])
    check(!request.header || request.header === header)
    request.header = header
    for (const item of chunk.entries) {
      check(!request.ids.has(item.id) && item.id !== chunk.id && item.id !== chunk.parent)
      check(request.root ? item.isDirectory : !/[\\/]/.test(item.name) && !['.', '..'].includes(item.name))
      request.ids.add(item.id)
      request.entries.push(item)
    }
    request.truncated ||= chunk.truncated
    if (!chunk.last) return
    clearTimeout(request.timer)
    this.pending = null
    this.current = Object.freeze({
      directory: Object.freeze({ id: chunk.id, name: chunk.name }),
      parent: chunk.parent ? Object.freeze({ id: chunk.parent }) : null,
      entries: Object.freeze(request.entries), truncated: !!request.truncated,
    })
    request.resolve(this.current)
  }

  close() {
    const pending = this.pending, channel = this.channel
    this.current = this.channel = this.pending = null
    if (pending) {
      clearTimeout(pending.timer)
      pending.reject(new Error('File browser closed'))
    }
    if (channel && channel.readyState !== 'closed') channel.close()
  }
}
