// /v1/admin/groups/* — device groups (§2.2).
import { authJson } from './auth.js'

const BASE = '/v1/admin/groups'

export async function getGroups() {
  const data = await authJson(BASE)
  const rows = Array.isArray(data) ? data : data?.items ?? data?.groups
  if (!Array.isArray(rows)) throw new Error('Invalid device group list')
  return {
    ...data,
    items: rows.map(row => ({
      ...row,
      device_count: row.device_count ?? row.deviceCount ?? null,
      created_at: row.created_at ?? row.createdAt,
    })),
  }
}

export function groupPayload(form, original = null) {
  const values = {
    name: form.name.trim(),
    description: (form.description || '').trim(),
    color: form.color || '',
  }
  if (original) {
    for (const key of Object.keys(values)) {
      if (values[key] === (original[key] || '')) delete values[key]
    }
  }
  return values
}

export function createGroup(data) {
  return authJson(BASE, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

export function updateGroup(id, data) {
  return authJson(`${BASE}/${id}`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

export function deleteGroup(id) {
  return authJson(`${BASE}/${id}`, { method: 'DELETE' })
}

export function addDevicesToGroup(groupId, deviceIds) {
  return authJson(`${BASE}/${groupId}/devices`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ device_ids: deviceIds }),
  })
}

export function removeDevicesFromGroup(groupId, deviceIds) {
  return authJson(`${BASE}/${groupId}/devices`, {
    method: 'DELETE',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ device_ids: deviceIds }),
  })
}

export function getGroupDevices(groupId) {
  return authJson(`${BASE}/${groupId}/devices`)
}
