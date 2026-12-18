import { onScopeDispose, ref, shallowRef, watch } from 'vue'
import { secureEndpoint } from '../api/deviceAccess.js'
import { userApi } from '../api/userApi.js'
import { listCloudTrust } from './trustedDevice.js'

// Only display grants issued by the active server for this browser account.
export function useBrowserTrust(auth, server = () => userApi.getServerUrl()) {
  const rows = shallowRef(new Map())
  const ready = ref(false)
  const failed = ref(false)
  let generation = 0
  let timer

  function reset() {
    generation++
    clearTimeout(timer)
    ready.value = false
    failed.value = false
    rows.value = new Map()
  }

  async function refresh() {
    const request = ++generation
    const endpoint = server()
    const user = auth.isLoggedIn ? auth.userInfo?.id : undefined
    function current() {
      return request === generation && endpoint === userApi.getServerUrl() &&
        userApi.getUserInfo()?.id === user && !!userApi.getToken() === !!user
    }
    if (!secureEndpoint(endpoint) || !current()) return reset()
    // Only a successful read can establish that a device has no saved grant.
    const next = await listCloudTrust(endpoint, user).catch(() => null)
    if (!current()) return
    clearTimeout(timer)
    failed.value = next === null
    rows.value = next ?? new Map()
    ready.value = true
    if (!next) return
    const expiry = Math.min(...[...next.values()].map(row => row.expiresAt).filter(Boolean))
    if (Number.isFinite(expiry)) {
      timer = setTimeout(refresh, Math.min(2_147_483_647, Math.max(0, expiry - Date.now())))
    }
  }

  function reload() {
    reset()
    refresh()
  }
  function storage(event) {
    if (!event.key || ['quickdesk_signaling_url', 'quickdesk_user_info', 'quickdesk_user_access_token'].includes(event.key)) {
      refresh()
    }
  }
  watch([server, () => auth.isLoggedIn, () => auth.userInfo?.id], reload, { immediate:true, flush:'sync' })
  window.addEventListener('storage', storage)
  window.addEventListener('focus', refresh)
  onScopeDispose(() => {
    window.removeEventListener('storage', storage)
    window.removeEventListener('focus', refresh)
    reset()
  })
  return { rows, ready, failed, refresh }
}
