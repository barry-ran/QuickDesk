// The server combines heartbeats and signaling. Do not infer online state
// from a recent timestamp or the existence of just one channel.
export function stateKey(device) {
  if (device.online === true) return 'devices.online'
  if (device.online !== false) return 'common.unknown'
  return 'devices.offline'
}

export function reasonKey(reason) {
  switch (reason) {
    case 'no_heartbeat_and_no_ws': return 'ops.noPresence'
    case 'heartbeat_missing': return 'ops.noHeartbeat'
    case 'ws_disconnected': return 'ops.noSignal'
    default: return 'common.unknown'
  }
}

export function formatTime(value, locale) {
  if (!value) return '—'
  const date = new Date(value)
  if (!Number.isFinite(date.valueOf()) || date.getFullYear() < 1970) return '—'
  return date.toLocaleString(locale, {year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false})
}
