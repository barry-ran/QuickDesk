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
  let revision = 0

  function replace(items) {
    revision++
    rows.value = items.filter(row => typeof row?.device_id === 'string' && row.device_id.trim())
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

  return { rows, loading, error, replace, refresh }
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
    // Never start a batch using favorite passwords before local grants load.
    if (trusts && !trusts.ready.value) return entries
    for (const row of sortedDeviceRows(devices.rows.value, false)) {
      const id = row.device_id.trim()
      if (entries.has(id)) continue
      entries.set(id, {
        id, name: displayName(row, false), accessCode: row.access_code || '',
        remoteOs: row.os || '', offline: row.online === false || row.logged_in === false,
        ...(presence.value === 'unknown' ? { unknown: true } : {}),
      })
    }
    for (const row of sortedDeviceRows(favorites.rows.value, true)) {
      const id = row.device_id.trim()
      const device = entries.get(id)
      if (device) {
        // Keep the owner's name and presence, even if the saved password is needed.
        if (!device.accessCode) device.accessCode = row.access_password || ''
      } else {
        entries.set(id, {
          id, name: displayName(row, true), accessCode: row.access_password || '',
          remoteOs: row.os || '', offline: row.online === false,
        })
      }
    }
    if (scope.value && trusts) {
      for (const [id, trust] of trusts.rows.value) {
        if (accountIds.value.has(id)) continue
        const current = entries.get(id)
        if (current) {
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
    if (active) await Promise.all([devices.refresh(), favorites.refresh()])
  }
  function onDevices(event) { devices.replace(event.detail.devices) }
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
      devices.replace([])
      favorites.replace([])
    })
    devices.replace(userSync.getDevices())
    devices.refresh({ ifStale: true })
    favorites.refresh()
  }, { immediate: true, flush: 'sync' })

  const online = computed(() => new Set(devices.rows.value.filter(row => presence.value !== 'unknown' && row.online === true &&
    row.logged_in !== false).map(row => row.device_id.trim())))
  const accountIds = computed(() => new Set(devices.rows.value.filter(row => !row.access_code).map(row => row.device_id.trim())))
  return { catalog, loading, error, refresh, online, accountIds, presence }
}
