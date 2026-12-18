import { computed, ref, shallowRef, watch } from 'vue'
import { userApi } from '../api/userApi.js'
import { userSync } from '../api/userSync.js'
import { displayName, sortedDeviceRows } from './deviceSort.js'
import { useDevicePresence } from './useDevicePresence.js'

// A snapshot or patch supersedes requests for that list only. A device update
// must not discard an in-flight favorites request, or vice versa.
function catalogList(fetchRows) {
  const rows = shallowRef([])
  const loading = ref(false)
  const error = ref(false)
  const ready = ref(false)
  let revision = 0

  function replace(items, confirmed = true) {
    revision++
    rows.value = items.filter(row => typeof row?.device_id === 'string' && row.device_id.trim())
    ready.value = confirmed
    loading.value = false
    error.value = false
  }

  async function refresh(options) {
    const request = ++revision
    loading.value = true
    error.value = false
    try {
      // Both list endpoints currently return all items without a cursor.
      const response = await fetchRows(options)
      if (request !== revision) return
      if (response?.ok && Array.isArray(response.data?.items)) {
        replace(response.data.items)
        return
      }
    } catch { /* keep the last successful list on network failure */ }
    if (request === revision) {
      loading.value = false
      error.value = true
    }
  }

  return { rows, loading, error, ready, replace, refresh }
}

export function useWallCatalog(scope, trusts) {
  const presence = useDevicePresence(scope)
  const devices = catalogList(options => userSync.refreshDevices(options))
  const favorites = catalogList(() => userApi.fetchFavorites())
  const loading = computed(() => devices.loading.value || favorites.loading.value ||
    !!(scope.value && trusts && !trusts.ready.value))
  const error = computed(() => devices.error.value || favorites.error.value)
  const catalog = computed(() => {
    const entries = new Map()
    // Membership in /me/devices determines the route. A V2 snapshot omits
    // codes, and a legacy snapshot can still contain an obsolete code.
    for (const row of sortedDeviceRows(devices.rows.value, false)) {
      const id = row.device_id.trim()
      if (entries.has(id)) continue
      const incomplete = typeof row.online !== 'boolean' ||
        (row.online && typeof row.logged_in !== 'boolean')
      entries.set(id, {
        id, name: displayName(row, false), account: true, accessCode: '',
        remoteOs: row.os || '', offline: row.online === false || row.logged_in === false,
        ...(row.online === true && row.logged_in === false ? { signedOut: true } : {}),
        ...(incomplete || presence.value === 'unknown' ? { unknown: true } : {}),
      })
    }
    // Wait for ownership and browser grants before considering saved passwords.
    // Account sessions do not depend on IndexedDB.
    if (!devices.ready.value || (trusts && (!trusts.ready.value || trusts.failed?.value))) return entries
    for (const row of sortedDeviceRows(favorites.rows.value, true)) {
      const id = row.device_id.trim()
      if (entries.has(id)) continue
      entries.set(id, {
        id, name: displayName(row, true), accessCode: row.access_password || '',
        remoteOs: row.os || '', offline: row.online === false || row.logged_in === false,
      })
    }
    if (scope.value && trusts) {
      for (const [id, trust] of trusts.rows.value) {
        const current = entries.get(id)
        if (current?.account) continue
        if (current) {
          current.accessCode = ''
          current.trust = trust
        } else if (trust.role === 'view' || trust.role === 'control') {
          entries.set(id, { id, name:id, remoteOs:'', offline:false, trust })
        }
      }
    }
    return entries
  })

  let active = false
  async function refresh() {
    if (active) await Promise.all([devices.refresh(), favorites.refresh(), trusts?.refresh?.()])
  }
  function onDevices(event) { devices.replace(event.detail.devices, userSync.hasDeviceSnapshot()) }
  function onFavorites(event) { favorites.replace(event.detail.favorites) }
  function onSnapshot(event) {
    onDevices(event)
    onFavorites(event)
  }

  watch(scope, (key, previous, onCleanup) => {
    if (!key) return
    active = true
    userSync.addEventListener('snapshot', onSnapshot)
    userSync.addEventListener('devices-changed', onDevices)
    userSync.addEventListener('favorites-changed', onFavorites)
    onCleanup(() => {
      active = false
      userSync.removeEventListener('snapshot', onSnapshot)
      userSync.removeEventListener('devices-changed', onDevices)
      userSync.removeEventListener('favorites-changed', onFavorites)
      devices.replace([], false)
      favorites.replace([])
    })
    devices.replace(userSync.getDevices(), userSync.hasDeviceSnapshot())
    devices.refresh({ ifStale: true })
    favorites.refresh()
  }, { immediate: true, flush: 'sync' })

  const online = computed(() => new Set(devices.rows.value.filter(row => presence.value !== 'unknown' && row.online === true &&
    row.logged_in === true).map(row => row.device_id.trim())))
  return { catalog, loading, error, refresh, online, presence }
}
