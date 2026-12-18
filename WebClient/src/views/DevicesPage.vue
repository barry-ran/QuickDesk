<template>
  <div>
    <h2 class="page-title">{{ $t('devices.title') }}</h2>

    <div v-if="!authState.isLoggedIn" class="card">
      <div class="empty-state">
        <div class="empty-icon">🔒</div>
        <p>{{ $t('devices.loginRequired') }}</p>
        <button class="btn btn-primary btn-sm" style="margin-top:12px;" @click="showLogin()">{{ $t('user.login') }}</button>
      </div>
    </div>

    <template v-else>
      <div style="display:flex;justify-content:flex-end;gap:8px;flex-wrap:wrap;margin-bottom:12px;">
        <router-link class="btn btn-secondary btn-sm" to="/wall">▦ {{ $t('wall.title') }}</router-link>
        <button class="btn btn-secondary btn-sm" @click="refresh">🔄 {{ $t('devices.refresh') }}</button>
      </div>

      <p v-if="presence" class="presence-alert" role="status">{{ t('devices.' + presence) }}</p>
      <!-- My Devices -->
      <DeviceInvitations ref="invitations" />
      <div class="card">
        <div class="card-title">{{ $t('devices.myDevices') }}</div>
        <div v-if="devicesReady && !presence && myDevices.length === 0" class="empty-state">
          <div class="empty-icon">📱</div>
          <p>{{ $t('devices.noDevices') }}</p>
        </div>
        <div v-for="d in sortedDevices" :key="d.device_id" class="device-item">
          <div :class="['device-status', statusClass(d)]"></div>
          <div class="device-info">
            <div class="device-name">{{ displayName(d, false) }}</div>
            <div class="device-id">
              {{ d.device_id }}
              <span v-if="statusClass(d) === 'unknown'" class="badge offline">{{ t('devices.statusUnknown') }}</span>
              <span v-else-if="!d.online" class="badge offline">{{ $t('devices.offline') }}</span>
              <span v-else-if="!d.logged_in" class="badge idle">{{ $t('devices.notLoggedIn') }}</span>
            </div>
          </div>
          <div class="device-actions">
            <button class="btn btn-secondary btn-sm" @click="invitations.open(d.device_id)">{{ t('connect.invite') }}</button>
            <template v-if="statusClass(d) === 'online'">
              <button class="btn btn-secondary btn-sm" :disabled="!!connecting"
                @click="connectDevice(d, 'view')">{{ t('connect.viewOnly') }}</button>
              <button class="btn btn-secondary btn-sm" :disabled="!!connecting"
                @click="connectDevice(d, 'file')">{{ t('connect.files') }}</button>
              <button class="btn btn-primary btn-sm" :disabled="!!connecting" @click="connectDevice(d)">
                {{ connecting === d.device_id ? '...' : $t('devices.connect') }}
              </button>
            </template>
            <button class="icon-btn" :title="$t('devices.setRemark')" @click="setRemark(d)">✏️</button>
            <button class="icon-btn danger" :title="$t('devices.unbind')" @click="unbindDevice(d.device_id)">🗑</button>
          </div>
        </div>
      </div>

      <!-- My Favorites -->
      <div class="card">
        <div class="card-title">{{ $t('devices.myFavorites') }}</div>
        <p v-if="trustsFailed && devicesReady && myFavorites.some(f => !ownedById.has(f.device_id))"
           class="presence-alert" role="status">{{ t('errors.TRUST_READ_FAILED') }}</p>
        <div v-if="myFavorites.length === 0" class="empty-state">
          <div class="empty-icon">⭐</div>
          <p>{{ $t('devices.noFavorites') }}</p>
        </div>
        <div v-for="f in sortedFavorites" :key="f.device_id" class="device-item">
          <span style="font-size:16px;flex-shrink:0;">⭐</span>
          <div class="device-info">
            <div class="device-name">{{ displayName(f, true) }}</div>
            <div class="device-id">{{ f.device_id }}
              <span v-if="!ownedById.has(f.device_id) && trusts.get(f.device_id)?.role"
                    class="badge">{{ t('access.trusted') }}</span>
            </div>
          </div>
          <div class="device-actions">
            <button class="btn btn-secondary btn-sm" :disabled="!!connecting || !canConnect(f)"
              @click="connectDevice(f, 'view')">{{ t('connect.viewOnly') }}</button>
            <button class="btn btn-secondary btn-sm" :disabled="!!connecting || !canConnect(f)"
              @click="connectDevice(f, 'file')">{{ t('connect.files') }}</button>
            <button
              class="btn btn-primary btn-sm"
              :disabled="!!connecting || !canConnect(f)"
              @click="connectDevice(f)"
            >
              {{ connecting === f.device_id ? '...' : $t('devices.connect') }}
            </button>
            <button class="icon-btn danger" :title="$t('devices.removeFavorite')" @click="removeFav(f.device_id)">✕</button>
          </div>
        </div>
      </div>

      <!-- Connection Logs -->
      <div class="card">
        <div class="card-title">{{ $t('devices.connectionLogs') }}</div>
        <div v-if="logs.length === 0" class="empty-state">
          <div class="empty-icon">📋</div>
          <p>{{ $t('devices.noLogs') }}</p>
        </div>
        <div v-for="log in logs.slice(0, 20)" :key="log.id" class="device-item">
          <div :class="['device-status', log.status === 'success' ? 'online' : 'offline']"></div>
          <div class="device-info">
            <div class="device-name">{{ log.device_id }}</div>
            <div class="device-id">{{ formatTime(log.created_at) }}{{ log.duration ? ` · ${Math.floor(log.duration/60)}m${log.duration%60}s` : '' }}</div>
          </div>
        </div>
      </div>
    </template>

    <!-- Remark Dialog -->
    <div v-if="remarkDialog.show" class="dialog-overlay" @click.self="remarkDialog.show = false">
      <div class="dialog">
        <div class="card-title">{{ $t('devices.setRemark') }}</div>
        <div class="form-group">
          <input v-model="remarkDialog.value" class="form-input" type="text" @keyup.enter="saveRemark" />
        </div>
        <div style="display:flex;gap:8px;">
          <button class="btn btn-primary" style="flex:1;" @click="saveRemark">{{ $t('account.save') }}</button>
          <button class="btn btn-secondary" style="flex:1;" @click="remarkDialog.show = false">{{ $t('user.cancel') }}</button>
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { computed, ref, inject, watch, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { sortedDeviceRows, displayName } from '../utils/deviceSort'
import { userApi } from '../api/userApi'
import { userSync } from '../api/userSync'
import { openRemoteSession } from '../utils/remoteLauncher'
import DeviceInvitations from '../components/DeviceInvitations.vue'
import { accountTicket, trustedTicket } from '../api/deviceAccess.js'
import { useBrowserTrust } from '../utils/useBrowserTrust.js'
import { useCredentialScope } from '../utils/useCredentialScope.js'
import { useDevicePresence } from '../utils/useDevicePresence.js'

const { t } = useI18n()
const showToast = inject('showToast')
const showLogin = inject('showLogin')
const authState = inject('authState')
const { rows: trusts, ready: trustsReady, failed: trustsFailed, refresh: refreshTrusts } = useBrowserTrust(authState)

const myDevices = ref([])
const devicesReady = ref(false)
const ownedById = computed(() => new Map(myDevices.value.map(row => [row.device_id, row])))
const invitations = ref(null)
const myFavorites = ref([])
const sortedDevices = computed(() => sortedDeviceRows(myDevices.value, false))
const sortedFavorites = computed(() => sortedDeviceRows(myFavorites.value, true))
const logs = ref([])
const remarkDialog = ref({ show: false, device: null, value: '' })
const connecting = ref(null)
const scope = useCredentialScope(() => { connecting.value = null })
const owner = computed(() => authState.isLoggedIn && authState.userInfo?.id)
const presence = useDevicePresence(owner)

function statusClass(d) {
  if (presence.value === 'unknown' || typeof d.online !== 'boolean') return 'unknown'
  if (!d.online) return 'offline'
  if (typeof d.logged_in !== 'boolean') return 'unknown'
  return d.logged_in ? 'online' : 'idle'
}

function canConnect(row) {
  if (!owner.value || presence.value === 'unknown') return false
  const owned = ownedById.value.get(row.device_id)
  if (owned) return statusClass(owned) === 'online'
  // Favorites may arrive before the first complete device list or vault read.
  return devicesReady.value && trustsReady.value && !trustsFailed.value &&
    row.online !== false && row.logged_in !== false
}

async function refresh() {
  await Promise.all([userSync.refreshDevices(), refreshTrusts(), loadFavorites(), loadLogs()])
}

let favoritesRequest = 0
let logsRequest = 0
async function loadFavorites() {
  const request = ++favoritesRequest
  const r = await userApi.fetchFavorites()
  if (request === favoritesRequest && r.ok && Array.isArray(r.data?.items)) myFavorites.value = r.data.items
}

async function loadLogs() {
  const request = ++logsRequest
  const r = await userApi.fetchConnectionLogs()
  if (request === logsRequest && r.ok && Array.isArray(r.data?.items)) logs.value = r.data.items
}

async function connectDevice(row, role = 'control') {
  if (connecting.value || !canConnect(row)) return
  const deviceId = row.device_id
  const owned = ownedById.value.get(deviceId)
  const remoteOs = owned?.os || row.os || ''
  const trust = trusts.value.get(deviceId)
  connecting.value = deviceId
  const request = scope.begin({ requireOwner: true })
  const current = () => request.current() && canConnect(row) && !!owned === ownedById.value.has(deviceId)
  const report = userSync.trackConnection(deviceId)
  try {
    if (!request.current()) return
    if (owned || trust) {
      const grant = owned ? await accountTicket(userApi,deviceId,role,request.signal)
        : await trustedTicket(userApi,deviceId,trust.key,role,request.signal)
      if (current() && !openRemoteSession({ deviceId, remoteOs, ...grant, role, report, separateWindow:true, allowSameTab:true }))
        showToast(t('wall.controlError'), 'error')
      return
    }
    const accessCode = row.access_password
    if (!accessCode) { showToast(t('devices.noAccessCode'), 'error'); return }
    const v = await userApi.verifyAccessCode(deviceId, accessCode, { signal: request.signal })
    if (!current() || trusts.value.has(deviceId)) return
    if (!v.ok) {
      report(v.code)
      // §2.10 / §2.15: on TOO_MANY_ATTEMPTS the server sets Retry-After
      // (seconds) so the UI can tell users how long to wait instead of
      // a vague "try again later".
      showToast(errorForCode(v.code, v.error, v.retryAfter), 'error')
      return
    }
    const signalToken = v.data?.signal_token
    if (!signalToken) { showToast(t('toast.networkError'), 'error'); return }
    if (!openRemoteSession({ deviceId, signalToken, accessCode, remoteOs, role, report, inviteRole: v.data?.invite_role, separateWindow: true }))
      showToast(t('wall.controlError'), 'error')
  } catch (error) {
    if (request.current()) {
      report(error.message)
      showToast(errorForCode(error.message, t('toast.networkError')), 'error')
    }
  } finally {
    connecting.value = null
  }
}

function errorForCode(code, fallback, retryAfter) {
  // §2.6 response code mapping to i18n keys (errors.* in locale files).
  // If the translation is missing fall back to the server-provided detail.
  if (code === 'TOO_MANY_ATTEMPTS' && retryAfter > 0) {
    return t('errors.TOO_MANY_ATTEMPTS_RETRY', { seconds: retryAfter })
  }
  if (code) {
    const key = `errors.${code}`
    const str = t(key)
    if (str !== key) return str
  }
  return fallback || t('toast.networkError')
}

function setRemark(device) {
  remarkDialog.value = { show: true, device, value: device.remark || device.device_name || '' }
}

// §2.2 / T5: PATCH for partial updates.
async function saveRemark() {
  const { device, value } = remarkDialog.value
  const r = await userApi.setDeviceRemark(device.device_id, value)
  if (!r.ok) {
    showToast(r.error || t('toast.networkError'), 'error')
    return
  }
  remarkDialog.value.show = false
  // Realtime `device.remark.changed` will refresh the list; fetch once as
  // belt-and-suspenders for snappy UI (§T8 refetch exception).
  await userSync.refreshDevices()
}

async function unbindDevice(deviceId) {
  if (!confirm(t('devices.confirmUnbind'))) return
  const r = await userApi.unbindDevice(deviceId)
  if (!r.ok) { showToast(r.error || t('toast.networkError'), 'error'); return }
  showToast(t('devices.unbindSuccess'), 'success')
  // Realtime will emit device.unbound; patch locally for snappier feedback.
  myDevices.value = myDevices.value.filter(d => d.device_id !== deviceId)
}

async function removeFav(deviceId) {
  await userApi.removeFavorite(deviceId)
  // Realtime favorite.removed will patch the cached list; mirror locally.
  myFavorites.value = myFavorites.value.filter(f => f.device_id !== deviceId)
}

function formatTime(ts) {
  if (!ts) return ''
  return new Date(ts).toLocaleString()
}

// Realtime handlers — prefer userSync's in-memory cache which the sync
// layer already patched (§T8: do NOT re-fetch on ordinary updates).
function onSyncSnapshot(e) {
  // stop() clears the mirror with a synthetic snapshot without a revision.
  devicesReady.value = e.detail.server_rev != null
  onDevicesChanged(e)
  onFavoritesChanged(e)
}
function onDevicesChanged(e) {
  myDevices.value = e.detail.devices.slice()
  if (e.detail.type === 'devices.refreshed') devicesReady.value = true
}
function onFavoritesChanged(e) {
  favoritesRequest++
  myFavorites.value = e.detail.favorites.slice()
}

userSync.addEventListener('snapshot', onSyncSnapshot)
userSync.addEventListener('devices-changed', onDevicesChanged)
userSync.addEventListener('favorites-changed', onFavoritesChanged)
watch(owner, (id, _, onCleanup) => {
  devicesReady.value = false
  favoritesRequest++
  logsRequest++
  logs.value = []
  myDevices.value = id ? userSync.getDevices() : []
  myFavorites.value = id ? userSync.getFavorites() : []
  if (!id) return
  let active = true
  onCleanup(() => { active = false })
  // A fresh cached list (including an empty one) does not emit devices-changed.
  userSync.refreshDevices({ ifStale: true }).then(result => {
    if (active && result?.ok && scope.ownerMatches()) devicesReady.value = true
  })
  loadLogs()
  if (!myFavorites.value.length) loadFavorites()
}, { immediate: true })

onBeforeUnmount(() => {
  userSync.removeEventListener('snapshot', onSyncSnapshot)
  userSync.removeEventListener('devices-changed', onDevicesChanged)
  userSync.removeEventListener('favorites-changed', onFavoritesChanged)
})
</script>

<style scoped>
.device-item {
  display: flex; align-items: center; gap: 12px;
  padding: 12px; border-radius: var(--radius);
  transition: background 0.15s;
}
.device-item:hover { background: rgba(255,255,255,0.05); }
.device-status { width: 10px; height: 10px; border-radius: 50%; flex-shrink: 0; }
.device-status.online { background: var(--success); }
.device-status.idle   { background: var(--warning); }
.device-status.offline { background: var(--text-disabled); }
.device-status.unknown { border: 1px solid var(--text-disabled); }
.presence-alert { margin-bottom: 12px; color: var(--warning); }
.device-info { flex: 1; min-width: 0; }
.device-name { font-size: 14px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.device-id { font-size: 12px; color: var(--text-secondary); font-family: 'Consolas', monospace; margin-top: 2px; }
.badge { margin-left: 6px; padding: 1px 6px; border-radius: 4px; font-size: 11px; font-family: inherit; }
.badge.offline { background: rgba(255,255,255,0.1); color: var(--text-secondary); }
.badge.idle    { background: rgba(255,193,7,0.15); color: var(--warning); }
.device-actions { display: flex; gap: 4px; flex-wrap: wrap; }
@media (max-width: 740px) {
  .device-item { flex-wrap: wrap; }
  .device-info { min-width: 110px; }
  .device-actions { flex-basis: 100%; }
}
.icon-btn { width: 28px; height: 28px; border: none; border-radius: 6px; background: transparent; color: var(--text-secondary); cursor: pointer; display: flex; align-items: center; justify-content: center; font-size: 14px; transition: all 0.15s; }
.icon-btn:hover { background: rgba(255,255,255,0.1); color: var(--text-primary); }
.icon-btn.danger:hover { background: rgba(244,67,54,0.2); color: var(--error); }

.dialog-overlay { position: fixed; inset: 0; background: rgba(0,0,0,0.5); z-index: 1000; display: flex; align-items: center; justify-content: center; }
.dialog { background: var(--bg-card); border: 1px solid var(--border); border-radius: 12px; padding: 24px; width: 320px; max-width: 90vw; }
</style>
