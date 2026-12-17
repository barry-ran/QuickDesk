// Store only ordinary playback choices. Authentication, recording, remote
// display resolution and permissions are deliberately outside these preferences.
const allowed = {
  audio: [true, false], framerate: [5, 15, 30, 60],
  framerateBoost: ['off', 'office', 'gaming'],
  bitrate: [0, 2, 5, 10, 50, 100].map(n => n * 1048576),
}

export function remotePreferences(server, device, store = localStorage) {
  let key
  try {
    const url = new URL(server)
    if (!device || url.username || url.password || url.search || url.hash) return null
    const user = JSON.parse(store.getItem('quickdesk_user_info') || '{}')?.id || 'guest'
    key = 'quickdesk_playback_v1:' + JSON.stringify([url.origin, url.pathname, user, device])
  } catch { return null }
  function read() {
    try {
      const raw = JSON.parse(store.getItem(key) || '{}')
      return Object.fromEntries(Object.keys(allowed).filter(k => allowed[k].includes(raw[k])).map(k => [k, raw[k]]))
    } catch { return {} }
  }
  function save(name, value) {
    if (!Object.hasOwn(allowed, name) || !allowed[name].includes(value)) return
    try { store.setItem(key, JSON.stringify({ ...read(), [name]: value })) } catch { /* storage disabled */ }
  }
  return { read, save }
}
