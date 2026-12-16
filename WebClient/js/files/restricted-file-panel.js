import { t } from '../i18n.js'
import { formatFileSize } from './file-manager-model.js'

// There is intentionally no editable path or generic RPC in this panel.
// Selection objects only live as long as the host's most recent listing.
export class RestrictedFilePanel {
  constructor(root, handler, { upload, download, fallback }) {
    this.root = root
    this.handler = handler
    this.browser = handler.fileBrowser
    this.upload = upload
    this.download = download
    this.fallback = fallback
    this.events = new AbortController()
    this.status = root.querySelector('[role=status]')
    this.list = root.querySelector('ul')
    this.location = root.querySelector('strong')
    const { signal } = this.events
    const button = action => root.querySelector('[data-action=' + action + ']')
    this.uploadButton = button('upload')
    this.upButton = button('up')
    button('drives').addEventListener('click', () => this.navigate(), { signal })
    button('refresh').addEventListener('click', () => this.navigate(this.browser.current?.directory), { signal })
    this.upButton.addEventListener('click', () => this.navigate(this.browser.current?.parent), { signal })
    this.uploadButton.addEventListener('click', () => {
      const folder = this.browser.current?.directory
      if (this.browser.canUpload(folder)) this.upload(folder)
    }, { signal })
    for (const type of ['fileTransferStarted', 'fileDownloadStarted', 'fileTransferComplete',
      'fileTransferError', 'fileDownloadComplete', 'fileDownloadError']) {
      handler.addEventListener(type, () => this.update(), { signal })
    }
    root.hidden = false
    this.navigate()
  }

  update() {
    const locked = this.browser.pending || this.handler.selectedTransferBusy || !this.browser.allowed
    for (const button of this.root.querySelectorAll('button')) button.disabled = !!locked
    const folder = this.browser.current?.directory
    this.upButton.disabled ||= !folder?.id
    this.uploadButton.disabled ||= !this.browser.canUpload(folder)
    if (this.handler.selectedTransferBusy) this.status.textContent = t('files.navigationLocked')
    else if (this.browser.current) this.status.textContent = this.browser.current.truncated
      ? t('files.listTruncated') : this.list.childElementCount
        ? t('files.itemCount', { count: this.list.childElementCount }) : t('files.empty')
  }

  async navigate(folder = null) {
    if (this.browser.pending || this.handler.selectedTransferBusy) return
    this.status.textContent = t('files.loading')
    this.location.textContent = ''
    this.list.replaceChildren()
    try {
      const loading = this.browser.list(folder)
      this.update()
      const listing = await loading
      if (this.events.signal.aborted || listing !== this.browser.current) return
      this.location.textContent = listing.directory.name || t('files.drives')
      const fragment = document.createDocumentFragment()
      for (const entry of listing.entries) {
        const row = document.createElement('li')
        const label = document.createElement(entry.isDirectory ? 'button' : 'span')
        label.textContent = (entry.isDirectory ? '▸  ' : '') + entry.name
        if (entry.isDirectory) label.addEventListener('click', () => this.navigate(entry))
        row.append(label)
        if (!entry.isDirectory) {
          const size = document.createElement('small')
          size.textContent = formatFileSize(entry.size)
          row.append(size)
        }
        if (this.browser.canDownload(entry)) {
          const save = document.createElement('button')
          save.textContent = t(entry.isDirectory ? 'files.saveZip' : 'files.download')
          save.title = entry.name
          save.addEventListener('click', () => {
            if (this.browser.canDownload(entry)) this.download(entry)
          })
          row.append(save)
        }
        fragment.append(row)
      }
      this.list.append(fragment)
      this.list.scrollTop = 0
      this.fallback(false)
    } catch {
      if (this.events.signal.aborted) return
      this.status.textContent = t('files.browserUnavailable')
      this.fallback(true)
    }
    this.update()
  }

  close() {
    this.events.abort()
    this.browser.close()
    this.root.hidden = true
    this.location.textContent = this.status.textContent = ''
    this.list.replaceChildren()
  }
}
