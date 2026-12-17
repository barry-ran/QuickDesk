export const lists = ['turn_urls','stun_urls','allowed_origins','admin_ip_whitelist']
export const secrets = ['api_key','turn_auth_secret','sms_access_key_secret']
const fields = ['site_enabled','site_name','turn_credential_ttl','sms_access_key_id','sms_sign_name','sms_template_code']

export function decodeSettings(data) {
  if (!data || typeof data.site_enabled !== 'boolean') throw new Error('settings')
  const values = Object.fromEntries(fields.map(k => [k, data[k] ?? '']))
  values.turn_credential_ttl ||= 86400
  for (const key of lists) {
    const separator = key === 'turn_urls' || key === 'stun_urls' ? /[\r\n,]/ : /\r?\n/
    values[key] = (data[key] || '').split(separator).map(v=>v.trim()).filter(Boolean)
  }
  values.secret_flags = {}
  values.clear = {}
  for (const key of secrets) {
    values.secret_flags[key] = data.secret_flags?.[key] ?? Boolean(data[key])
    values[key] = ''
    values.clear[key] = false
  }
  values.client_ip = data.client_ip || ''
  return values
}

// Only send fields the operator intentionally changed. A blank credential
// input means keep the server value, never write a mask or an old snapshot.
export function settingsPatch(form, base) {
  const patch = {}
  for (const key of fields) {
    const value = typeof form[key] === 'string' ? form[key].trim() : form[key]
    if (value !== base[key] && form[key] !== base[key]) patch[key] = value
  }
  for (const key of lists) {
    const value = form[key].map(s=>s.trim()).filter(Boolean).join('\n')
    if (value !== base[key].join('\n')) patch[key] = value
  }
  for (const key of secrets) {
    if (form.clear[key] && base.secret_flags[key]) patch[key] = ''
    else if (form[key]) patch[key] = form[key]
  }
  return patch
}

export function validUrl(text, originOnly = false) {
  try {
    if (!/^https?:\/\//i.test(text) || /[\s\\]/.test(text)) return false
    const url = new URL(text)
    if (url.username || url.password || !url.hostname) return false
    return !originOnly || (url.pathname === '/' && !url.search && !url.hash)
  } catch { return false }
}

export function validServer(value, key) {
  if (key === 'allowed_origins') return validUrl(value, true)
  if (key === 'admin_ip_whitelist') {
    const [address, mask, ...extra] = value.split('/')
    const v6 = address.includes(':')
    if (extra.length || mask !== undefined && (!/^\d+$/.test(mask) || +mask > (v6?128:32))) return false
    if (!v6) return address.split('.').length === 4 && address.split('.').every(n=>/^(0|[1-9]\d{0,2})$/.test(n) && +n<=255)
    try {
      if (!/^[a-f0-9:.]+$/i.test(address)) return false
      return new URL('http://['+address+']/').hostname.startsWith('[')
    } catch { return false }
  }
  const match = /^(turns?|stun):(\[[\da-f:.]+\]|[a-z0-9._-]+)(?::(\d{1,5}))?(\?transport=(tcp|udp))?$/i.exec(value)
  if (!match || (match[3] && (+match[3] < 1 || +match[3] > 65535))) return false
  if (key === 'stun_urls' && match[4]) return false
  if (match[1].toLowerCase() === 'turns' && match[5]?.toLowerCase() === 'udp') return false
  return match[1].toLowerCase().startsWith(key.slice(0,4)) && validUrl('https://'+match[2])
}

export function validateSettings(form, base) {
  if (!form.site_name.trim()) return ['site_name','ops.nameRequired']
  const ttl = form.turn_credential_ttl
  if (!Number.isInteger(ttl) || ttl<300 || ttl>604800) return ['turn_credential_ttl','ops.ttlError']
  for (const key of secrets) {
    if (form[key] && !form[key].trim()) return [key,'ops.blankKey']
  }
  for (const key of lists) {
    if (JSON.stringify(form[key]) === JSON.stringify(base[key])) continue
    const seen = new Set()
    for (const [i, item] of form[key].entries()) {
      const value = item.trim()
      if (!value || !validServer(value,key)) return [key,'ops.badEntry',i]
      if (seen.has(value)) return [key,'ops.duplicate',i]
      seen.add(value)
    }
  }
  return null
}

function localeMap(raw, list) {
  const data = raw ? (typeof raw === 'string' ? JSON.parse(raw) : raw) : {}
  if (!data || typeof data !== 'object' || Array.isArray(data)) throw new Error('preset')
  const result = {...data}
  for (const lang of ['zh_CN','en_US']) {
    const v = data[lang] ?? (list ? [] : '')
    if (list ? !Array.isArray(v) || v.some(row => !row || typeof row!=='object' || Array.isArray(row) || ['text','url','icon'].some(k=>row[k]!=null && typeof row[k]!=='string')) : typeof v !== 'string') {
      throw new Error('preset')
    }
    result[lang] = v
  }
  return result
}

export function decodePreset(data) {
  if (!data || !('notice' in data) || !('links' in data)) throw new Error('preset')
  return {
    min_version: data.min_version || '', webclient_url: data.webclient_url || '',
    notice:localeMap(data.notice,false), links:localeMap(data.links,true)
  }
}
export function validatePreset(form) {
  const version = form.min_version.trim()
  if (version && (!/^\d+(\.\d+){0,3}$/.test(version) || version.split('.').some(n=>+n>2147483647))) return ['min_version','ops.badVersion']
  const url = form.webclient_url.trim()
  if (url && !validUrl(url)) return ['webclient_url','ops.badUrl']
  for (const lang of ['zh_CN','en_US']) {
    for (const [i,row] of form.links[lang].entries()) {
      if (typeof row.text !== 'string' || !row.text.trim()) return ['links','ops.nameRequired',i,lang,'text']
      if (typeof row.url !== 'string' || !validUrl(row.url.trim())) return ['links','ops.badUrl',i,lang,'url']
      if (row.icon && !/^[0-9a-f]{4}$/i.test(row.icon.trim())) return ['links','ops.badIcon',i,lang,'icon']
    }
  }
  return null
}

export function encodePreset(form) {
  const links = {...form.links}
  for (const lang of ['zh_CN','en_US']) {
    links[lang] = links[lang].map(r=>({...r,icon:(r.icon||'').trim(),text:r.text.trim(),url:r.url.trim()}))
  }
  return { min_version:form.min_version.trim(), webclient_url:form.webclient_url.trim(),
    notice:JSON.stringify(form.notice),links:JSON.stringify(links) }
}
