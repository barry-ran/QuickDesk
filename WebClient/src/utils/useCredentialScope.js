import { inject, onScopeDispose, watch } from 'vue'
import { userApi } from '../api/userApi.js'

// One request per UI intent. A second tab can change storage while this
// tab's Vue store still shows the old account. Invalidate on both paths.
export function useCredentialScope(onChange) {
  const auth = inject('authState')
  let active
  const server = userApi.getServerUrl()
  function cancel() {
    active?.abort()
    active = null
  }
  function invalidate() {
    cancel()
    onChange?.()
  }
  function storage(event) {
    if (event.key === null || ['quickdesk_signaling_url', 'quickdesk_user_info', 'quickdesk_user_access_token'].includes(event.key)) {
      invalidate()
    }
  }
  window.addEventListener('storage', storage)
  watch(() => [auth.isLoggedIn, auth.userInfo?.id], invalidate, { flush: 'sync' })
  onScopeDispose(() => {
    window.removeEventListener('storage', storage)
    invalidate()
  })
  function ownerMatches() {
    const user = userApi.getUserInfo()?.id
    return !!(auth.isLoggedIn && user && user === auth.userInfo?.id && userApi.getToken() &&
      userApi.getServerUrl() === server && userApi.matchesServer(server))
  }
  function begin({ requireOwner = false } = {}) {
    cancel()
    const controller = active = new AbortController()
    const endpoint = userApi.getServerUrl()
    const user = userApi.getUserInfo()?.id
    const token = userApi.getToken()
    const current = () => active === controller && userApi.getServerUrl() === endpoint &&
      userApi.getUserInfo()?.id === user && userApi.getToken() === token &&
      (!requireOwner || ownerMatches())
    return { current, signal: controller.signal }
  }
  return { begin, cancel, ownerMatches }
}
