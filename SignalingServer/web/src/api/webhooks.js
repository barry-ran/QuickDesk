// /v1/admin/webhooks/* (§2.2). Test delivery uses sub-resource form
// `/:id/test` because gin/httprouter rejects `:param:verb` patterns
// (see W1 deviation in the refactor doc).
import { authJson } from './auth.js'

const BASE = '/v1/admin/webhooks'

export function getWebhooks() { return authJson(BASE) }

export function getWebhook(id) { return authJson(`${BASE}/${id}`) }

export function createWebhook(data) {
  return authJson(BASE, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

// PATCH per §2.2.
export function updateWebhook(id, data) {
  return authJson(`${BASE}/${id}`, {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(data),
  })
}

export function deleteWebhook(id) {
  return authJson(`${BASE}/${id}`, { method: 'DELETE' })
}

// §2.2: webhook test delivery. Uses sub-resource form `/:id/test`
// (not the AIP-136 colon-action `:test`) because gin/httprouter cannot
// register a literal suffix on a wildcard segment — see comment in
// cmd/signaling/main.go where the route is registered.
export async function testWebhook(id, fingerprint) {
  if (!fingerprint) throw new Error('Missing receiver fingerprint')
  try {
    const result = await authJson(`${BASE}/${id}/test`, {
      method: 'POST',
      headers: { 'X-Webhook-Fingerprint': fingerprint },
    })
    if (result?.delivered !== true || !(result.http_status >= 200 && result.http_status < 300)) {
      throw new Error('Missing delivery acknowledgement')
    }
    return result
  } catch (error) {
    if (error.code === 'WEBHOOK_DELIVERY_FAILED' && error.problem?.result?.delivered === false) {
      return error.problem.result
    }
    throw error
  }
}

export function webhookEvents(raw) {
  try {
    const events = typeof raw === 'string' ? JSON.parse(raw) : raw
    return Array.isArray(events) ? [...new Set(events.filter(name => typeof name === 'string'))] : []
  } catch {
    return []
  }
}

export function webhookChanges(form) {
  const changes = { name: form.name.trim(), enabled: form.enabled, events: [...form.events] }
  if (form.url.trim()) changes.url = form.url.trim()
  if (form.clearSecret) changes.secret = ''
  else if (form.secret) changes.secret = form.secret
  return changes
}
