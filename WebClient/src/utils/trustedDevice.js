// The browser persists an origin-bound, non-extractable AES key and a sealed
// rotating secret. The public index includes neither the secret nor the PIN.
export function trustedKey(server, device, user) {
  return JSON.stringify([new URL(server).href, String(user || 'guest'), device])
}

export function allowsRole(ceiling, role) {
  return ['view', 'file', 'control'].includes(role) && (ceiling === 'control' || ceiling === role)
}

export function validCloudTrust(trust) {
  return /^[a-f0-9]{64}$/.test(trust?.id) && /^QDT1-[a-f0-9]{64}$/.test(trust?.secret) &&
    allowsRole('control', trust.role) && Date.parse(trust.expires_at) > Date.now()
}

export async function sealTrust(name, value) {
  const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'])
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const encoder = new TextEncoder()
  const data = await crypto.subtle.encrypt({ name:'AES-GCM', iv, additionalData:encoder.encode(name) }, key,
    encoder.encode(JSON.stringify(value)))
  return { key, iv, data }
}

export async function unsealTrust(name, value) {
  const data = await crypto.subtle.decrypt({
    name:'AES-GCM', iv:value.iv, additionalData:new TextEncoder().encode(name),
  }, value.key, value.data)
  const trust = JSON.parse(new TextDecoder().decode(data))
  if (!trust?.id || !trust.secret || !(Date.parse(trust.expires_at) > Date.now())) throw new Error('TRUST_INVALID')
  return trust
}

async function store(name, mode, value) {
  if (!globalThis.indexedDB || !globalThis.crypto?.subtle) throw new Error('TRUST_STORAGE')
  const db = await new Promise((resolve, reject) => {
    const request = indexedDB.open('quickdesk-trusted-v1', 1)
    request.onupgradeneeded = () => request.result.createObjectStore('grants')
    request.onerror = () => reject(new Error('TRUST_STORAGE'))
    request.onsuccess = () => resolve(request.result)
  })
  try {
    return await new Promise((resolve, reject) => {
      const tx = db.transaction('grants', mode === 'read' || mode === 'keys' ? 'readonly' : 'readwrite')
      const table = tx.objectStore('grants')
      const request = mode === 'keys' ? table.getAllKeys() :
        mode === 'read' ? table.get(name) : mode === 'forget' ? table.delete(name) : table.put(value,name)
      tx.oncomplete = () => resolve(request.result)
      tx.onabort = () => reject(new Error('TRUST_STORAGE'))
    })
  } finally { db.close() }
}

export const forgetTrust = name => store(name,'forget')
export const saveTrust = async (name, trust) => store(name,'write',await sealTrust(name,trust))
export async function loadTrust(name) {
  const value = await store(name,'read')
  if (!value) throw new Error('TRUST_MISSING')
  return unsealTrust(name,value)
}

// Never expose the decrypted grants to the Vue store. Retain a marker for
// invalid entries so a favorite cannot silently fall back to an old password.
export async function listCloudTrust(server, user) {
  const keys = await store(null, 'keys')
  const rows = new Map()
  for (const key of keys) {
    let id
    try {
      id = JSON.parse(key)?.[2]
    } catch { continue }
    if (!/^\d{9}$/.test(id) || key !== trustedKey(server, id, user)) continue
    const grant = await loadTrust(key).catch(() => null)
    rows.set(id, validCloudTrust(grant)
      ? { deviceId: id, key, role: grant.role, expiresAt: Date.parse(grant.expires_at) }
      : { deviceId: id, key, role: '', expiresAt: 0 })
  }
  return rows
}
