// /v1/admin/stats|system/status|connections|trends|activity (§2.2).
import { authJson } from './auth.js'

const BASE = '/v1/admin'

export function getStats()          { return authJson(`${BASE}/stats`) }
export function getRecordingUsage() { return authJson(`${BASE}/recordings:storage`) }
export function getSystemStatus()   { return authJson(`${BASE}/system/status`) }
export function getConnectionStatus(){ return authJson(`${BASE}/connections?summary=1`) }

export function getTrends(range = '24h') {
  return authJson(`${BASE}/trends?range=${encodeURIComponent(range)}`)
}

export function getActivity(params = {}) {
  const q = new URLSearchParams()
  for (const key of ['cursor','limit','date_range','status','device_id']) {
    if (params[key]) q.set(key,params[key])
  }
  return authJson(`${BASE}/activity?${q}`)
}
