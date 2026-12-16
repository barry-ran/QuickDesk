// /v1/admin/audit-logs (§2.2).
import { authJson } from './auth.js'
import { downloadFile } from './system.js'

const BASE = '/v1/admin/audit-logs'

export const auditActions = [
  'admin.login',
  'admin.login.totp',
  'admin.logout',
  'admin.refresh.family_break',
  'admin.create',
  'admin.update',
  'admin.password.reset',
  'admin.delete',
  'user.create',
  'user.update',
  'user.delete',
  'user.batch',
  'user.device_count',
  'user.sessions.revoke',
  'settings.update',
  'preset.update',
  'device.batch',
  'device.delete',
  'device.unbind',
  'device.secret.rotate',
  'group.create',
  'group.update',
  'group.delete',
  'webhook.create',
  'webhook.update',
  'webhook.test',
  'webhook.delete',
  'log.download',
  'audit.export',
  'recording.delete',
  'recording.sweep',
]

// Element Plus supplies local midnights. Advancing by a calendar day rather
// than 24 hours also handles daylight-saving transitions.
export function auditDates(range) {
  if (!range?.length) return {}
  const dates = {}
  if (range[0]) {
    const start = new Date(range[0])
    start.setHours(0, 0, 0, 0)
    dates.dateFrom = start.toISOString()
  }
  if (range[1]) {
    const end = new Date(range[1])
    end.setHours(0, 0, 0, 0)
    end.setDate(end.getDate() + 1)
    dates.dateBefore = end.toISOString()
  }
  return dates
}

function auditQuery(params) {
  const q = new URLSearchParams()
  if (params.action) q.set('action', params.action)
  if (params.admin) q.set('admin', params.admin.trim())
  if (params.dateFrom) q.set('date_from', params.dateFrom)
  if (params.dateBefore) q.set('date_before', params.dateBefore)
  else if (params.dateTo) q.set('date_to', params.dateTo)
  return q
}

export function getAuditLogs(params = {}) {
  const q = auditQuery(params)
  if (params.cursor) q.set('cursor', params.cursor)
  if (params.limit || params.size) q.set('limit', params.limit || params.size)
  const query = q.toString()
  return authJson(`${BASE}${query ? `?${query}` : ''}`)
}

export function exportAuditLogs(format, params = {}) {
  const q = auditQuery(params)
  q.set('format', format)
  return downloadFile(`${BASE}:export?${q}`)
}
