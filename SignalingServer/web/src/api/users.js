// /v1/admin/users/* — business user CRUD (§2.2).
//
// Notes vs. the legacy /api/v1/admin/user-list path used pre-refactor:
//   • Path moved from /admin/user-list → /admin/users (§2.2)
//   • PATCH replaces PUT for partial updates
//   • New: POST /admin/users/:id/sessions:revoke kicks every active
//     session for a user (§2.17)
//   • Batch endpoint moved to /admin/users:batch (colon-action style)

import { authJson } from './auth.js'

const BASE = '/v1/admin/users'

export function normalizeUser(row) {
  const channel = row.channel_type ?? row.channelType
  return {
    ...row,
    created_at: row.created_at ?? row.createdAt,
    device_count: row.device_count ?? row.deviceCount ?? 0,
    channel_type: channel === '鍏ㄧ悆' ? '全球' : channel,
    status: row.status === true || row.status === 1 || row.status === 'true',
  }
}

export async function getUsers(params = {}) {
  const data = await authJson(`${BASE}${buildQuery(params)}`)
  const rows = Array.isArray(data) ? data : data?.items ?? data?.users
  if (!Array.isArray(rows)) throw new Error('Invalid user list')
  return {
    items: rows.map(normalizeUser),
    total: typeof data.total === 'number' ? data.total : null,
    next_cursor: data.next_cursor || '',
  }
}

export function getUser(id)         { return authJson(`${BASE}/${id}`) }
export function getUserDetail(id)   { return authJson(`${BASE}/${id}/details`) }

// Only send fields the operator changed. This keeps an older edit dialog
// from overwriting a newer status or profile update from another administrator.
export function userPayload(form, previous = null) {
  const values = {
    username: form.username.trim(),
    phone: form.phone?.trim() || '',
    email: form.email?.trim() || '',
    level: form.level,
    channel_type: form.channel_type,
    device_count: form.device_count,
    status: form.status,
  }
  if (previous) {
    delete values.username
    for (const name of Object.keys(values)) {
      if (values[name] === previous[name]) delete values[name]
    }
  }
  if (form.password) values.password = form.password
  return values
}

export function createUser(data) {
  return authJson(BASE, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

export function updateUser(id, data) {
  return authJson(`${BASE}/${id}`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

export function deleteUser(id) {
  return authJson(`${BASE}/${id}`, { method: 'DELETE' })
}

// §2.2: POST /v1/admin/users:batch body = { ids:[...], op, level? }.
// Server contract (admin_users_handler.go):
//   op ∈ {enable, disable, delete, set_level}
//   level required when op=set_level
export function batchUsers(op, ids, level) {
  const body = { ids, op }
  if (level !== undefined && level !== null && level !== '') body.level = level
  return authJson(`${BASE}:batch`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
}

// §2.17: kick a user off every active session and emit session.revoked.
export function revokeUserSessions(id) {
  return authJson(`${BASE}/${id}/sessions:revoke`, { method: 'POST' })
}

// PATCH /v1/admin/users/:id/device-count body = { device_count: N }.
// Server's adminPatchUserReq uses snake_case `device_count`
// (admin_users_handler.go — unified snake_case per architect review).
export function updateUserDeviceCount(id, deviceCount) {
  return authJson(`${BASE}/${id}/device-count`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ device_count: deviceCount }),
  })
}

// ------------------------------------------------------------------------

function buildQuery(params) {
  const q = new URLSearchParams()
  if (params.cursor) q.set('cursor', params.cursor)
  if (params.limit)  q.set('limit',  params.limit)
  if (params.size && !params.limit) q.set('limit', params.size)
  if (params.sort)  q.set('sort',  params.sort)
  if (params.order) q.set('order', params.order)
  if (params.search) q.set('search', params.search)
  if (params.level) q.set('level', params.level)
  if (params.status !== undefined && params.status !== '') q.set('status', params.status)
  // Server reads `channel_type` (snake_case, unified per architect review).
  // Callers may pass either snake_case (preferred) or the legacy camelCase
  // key; forward whichever is non-empty.
  const channelType = params.channel_type ?? params.channelType
  if (channelType) q.set('channel_type', channelType)
  const qs = q.toString()
  return qs ? `?${qs}` : ''
}
