// Launcher for the legacy remote.html session.
//
// §2.18 / §2.6: the access_code MUST NOT appear in the remote.html URL.
// The Vue shell already performed POST /v1/devices/:id/access-code:verify
// and obtained a signal_token. We hand off to the
// remote window via two channels:
//
//   • URL: A random reference, not a credential.
//   • sessionStorage: quickdesk_remote_handoff__<reference> = {signal_token, access_code}
//     The SPAKE2 auth still needs the access_code as shared secret
//     (§2.6 "同样可验证"). sessionStorage is same-origin only and is
//     cleared by remote-main.js after it reads the entry.

import { remoteScope } from '../../js/storage/remote-scope.js'

const pendingWindows = new WeakMap()

export function onRemoteFailure(event) {
  if (event.origin !== window.location.origin || event.data?.type !== 'quickdesk-host-offline') return
  const attempt = pendingWindows.get(event.source)
  if (!attempt || attempt.deviceId !== event.data.deviceId || attempt.serverUrl !== event.data.serverUrl) return
  pendingWindows.delete(event.source)
  attempt.report('HOST_OFFLINE')
}

export function openRemoteSession({ deviceId, signalToken, accessCode, accessSource, remoteOs = '', display = null, separateWindow = false, role = 'control', inviteRole, allowSameTab = false, lan = null, report }) {
  const invitation = accessCode?.startsWith('QDI1-')
  // A V2 grant shares the invitation wire format and role ceiling. Only the
  // authorization API can distinguish it from a visitor's invitation.
  if (accessSource && accessSource !== (invitation ? 'grant' : 'legacy-account')) return false
  if (invitation) {
    if (!['control', 'file', 'view'].includes(inviteRole)) return false
    if (inviteRole !== 'control') role = inviteRole
    separateWindow = true
  }
  const serverUrl = lan?.url || localStorage.getItem('quickdesk_signaling_url')
    || 'wss://qdsignaling.quickcoder.cc'
  const scope = lan ? null : remoteScope(serverUrl)
  if (!lan && !scope) return false
  const codec = localStorage.getItem('quickdesk_video_codec') || 'AV1'

  // Stash the access_code keyed by a random reference so the remote window can
  // pick it up. sessionStorage is copied into new same-origin tabs opened
  // via window.open(same-origin target).
  const reference = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('')
  const key = `quickdesk_remote_handoff__${reference}`
  try {
    sessionStorage.setItem(key, JSON.stringify({
      access_code: accessCode,
      signal_token: signalToken,
      server: serverUrl,
      scope,
      access_source: accessSource,
      lanClientId: lan?.clientId,
      device_id: deviceId,
      remote_os: remoteOs,
      role,
      invitation,
      display: display?.mediaStreamId ? { mediaStreamId: display.mediaStreamId, screenId: display.screenId } : null,
      created_at: Date.now(),
    }))
  } catch { return false }

  const params = new URLSearchParams({
    server: serverUrl,
    device: deviceId,
    ref: reference,
    codec,
  })

  if (lan) params.set('lan','1')
  const url = `remote.html?${params.toString()}`
  const isMobile = /Android|iPhone|iPad|iPod/i.test(navigator.userAgent)
  if (isMobile) {
    window.location.href = url
  } else if (separateWindow || role !== 'control') {
    // A reused named tab does not inherit a new sessionStorage snapshot.
    // Only the newly opened control tab needs the handoff, never the wall.
    const target = window.open(url, '_blank')
    if (!lan && report && target && typeof target === 'object') {
      pendingWindows.set(target, { deviceId, serverUrl, report })
    }
    if (!target && allowSameTab) {
      window.location.href = url
      return true
    }
    sessionStorage.removeItem(key)
    return !!target
  } else {
    window.open(url, `quickdesk_${deviceId}`)
    sessionStorage.removeItem(key)
  }
  return true
}
