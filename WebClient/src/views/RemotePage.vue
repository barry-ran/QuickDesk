<template>
  <div>
    <h2 class="page-title">{{ $t('connect.title') }}</h2>
    <div class="connect-grid">
      <!-- Connect Form -->
      <div class="card">
        <div class="form-group">
          <div class="device-label">
            <label for="device-id">{{ method === 'lan' ? t('access.address') : t('access.target') }}</label>
            <button class="share" v-if="method !== 'lan' && validDevice" @click="share"><DeskIcon name="link" :size="15"/>{{ t('access.share') }}</button>
          </div>
          <input id="device-id" v-model.trim="target" class="form-input" type="text" autocapitalize="off" :spellcheck="false"
                 :placeholder="method === 'lan' ? '192.168.1.20:53211' : t('access.targetHint')" autocomplete="off" @keyup.enter="focusCredential"/>
        </div>
        <div class="access-options">
          <label>{{ t('access.method') }}
            <select class="form-input" data-testid="access-method" v-model="method" @change="suggestAccess = false">
              <option value="code">{{ t('access.code') }}</option>
              <option value="password">{{ t('access.password') }}</option>
              <option value="manual">{{ t('access.manual') }}</option>
              <option value="trusted">{{ t('access.trusted') }}</option>
              <option value="lan">{{ t('access.lan') }}</option>
              <option v-if="authState.isLoggedIn" value="account">{{ t('access.account') }}</option>
            </select>
          </label>
          <label>{{ t('access.role') }}
            <select class="form-input" data-testid="access-role" v-model="role">
              <option value="control">{{ t('access.control') }}</option>
              <option value="view">{{ t('connect.viewOnly') }}</option>
              <option value="file">{{ t('connect.files') }}</option>
            </select>
          </label>
        </div>
        <div class="form-group" v-if="method === 'lan'">
          <label class="trust-choice">{{ t('access.localVerification') }}
            <select class="form-input" v-model="lanMode" data-testid="lan-method">
              <option value="code">{{ t('access.lanCode') }}</option>
              <option value="pair">{{ t('access.manual') }}</option>
              <option value="trusted">{{ t('access.trusted') }}</option>
            </select>
          </label>
          <p class="hint">{{ t('access.localOnly') }}</p>
        </div>
        <p v-if="method === 'account'" class="hint form-group">{{ t('access.owned') }}</p>
        <div class="form-group" v-if="method === 'manual' || (method === 'lan' && lanMode === 'pair')">
          <template v-if="method === 'manual'">
            <label for="visitor">{{ t('access.name') }}</label>
            <input id="visitor" ref="visitorInput" v-model="visitor" class="form-input" maxlength="64" :disabled="connecting" @keyup.enter="connect"/>
          </template>
          <label class="trust-choice">{{ t('access.trust') }}
            <select class="form-input" data-testid="trust-days" v-model.number="trustDays" :disabled="connecting || !storageAvailable">
              <option :value="0">{{ t('access.once') }}</option>
              <option v-for="value in [1,7,30]" :key="value" :value="value">{{ t('access.days',{ n:value }) }}</option>
            </select>
          </label>
          <p v-if="method === 'manual'" class="hint" aria-live="polite">{{ waiting ? t('access.wait', { n: waiting }) : t('access.ask') }}</p>
        </div>
        <div class="form-group" v-if="method === 'lan' && lanMode === 'trusted'">
          <p class="hint">{{ t('access.localBound') }}</p>
          <button class="btn btn-secondary btn-sm" :disabled="connecting || !lanHost" @click="revokeLocal">{{ t('access.localRevoke') }}</button>
        </div>
        <div class="form-group" v-if="method === 'trusted'">
          <p class="hint" aria-live="polite">{{ currentTrust ? trustLabel(currentTrust) : t('access.trustedHint') }}</p>
          <p v-if="currentTrust?.role && !allowsRole(currentTrust.role, role)" class="hint error">{{ t('errors.TRUST_SCOPE') }}</p>
          <button class="btn btn-secondary btn-sm" :disabled="connecting || !deviceId" @click="forget">{{ t('access.forget') }}</button>
        </div>
        <div class="form-group" v-if="needsSecret">
          <label for="secret">{{ method === 'lan' ? t('access.lanCode') : method === 'password' ? t('access.password') : t('access.code') }}</label>
          <input id="secret" ref="accessCodeInput" v-model="accessCode" class="form-input" type="password" :placeholder="method === 'lan' ? 'QDL1-…' : method === 'password' ? t('access.password') : t('connect.accessCodePlaceholder')" autocomplete="off" @keyup.enter="connect" />
        </div>
        <div v-if="errorMsg" class="hint error" role="alert"><DeskIcon name="info" :size="16"/>{{ errorMsg }}</div>
        <div v-if="lanReview" class="local-review" data-testid="lan-review" role="status">
          <span>{{ t('access.verifyLocal', { id:lanReview.device }) }}</span>
          <strong>{{ lanReview.code }}</strong>
          <button class="btn btn-primary btn-full" @click="resolveReview(true)">{{ t('access.checked') }}</button>
        </div>
        <p v-else-if="connecting && method === 'lan'" class="hint">{{ t('access.localWaiting') }}</p>
        <button class="btn btn-secondary btn-full" v-if="waiting || connecting && method === 'lan'" @click="scope.cancel()">{{ t('user.cancel') }}</button>
        <button v-else ref="connectButton" class="btn btn-primary btn-full" :disabled="connecting" @click="connect">
          {{ connecting ? '...' : method === 'manual' ? t('access.send') : t('connect.button') }}
          <DeskIcon v-if="!connecting" name="arrow" :size="17"/>
        </button>
        <details v-if="method !== 'lan'" class="endpoint" :open="customServer">
          <summary><DeskIcon name="down" :size="15"/><span>{{ t('connect.server') }} · {{ hostName }}</span></summary>
          <input v-model="serverUrl" class="form-input" type="text" :aria-label="t('connect.server')" :placeholder="t('settings.signalingServerPlaceholder')" />
        </details>
      </div>

      <!-- Connection History -->
      <div class="card">
        <template v-if="savedTrusts.length && method !== 'lan'">
          <div class="card-title"><DeskIcon name="monitor" :size="19"/>{{ t('access.saved') }}<span>{{ savedTrusts.length }}</span></div>
          <div class="history-list saved-trusts">
            <div v-for="item in savedTrusts" :key="item.deviceId" class="history-item">
              <button class="history-fill" :disabled="connecting" @click="selectTrust(item)">
                <span class="history-info">
                  <span class="history-device">{{ item.deviceId }}</span>
                  <span class="history-meta">{{ trustLabel(item) }}</span>
                </span>
                <DeskIcon class="open-icon" name="open" :size="16"/>
              </button>
            </div>
          </div>
        </template>
        <div class="card-title"><DeskIcon name="history" :size="19"/>{{ $t('history.title') }}<span v-if="history.length">{{ history.length }}</span></div>
        <div v-if="history.length === 0" class="empty-state">
          <div class="empty-icon"><DeskIcon name="history" :size="32"/></div>
          <p>{{ $t('history.empty') }}</p>
        </div>
        <div v-else class="history-list">
          <div v-for="item in history" :key="item.deviceId" class="history-item">
            <button class="history-fill" :title="t('history.fill')" @click="fillFromHistory(item)">
              <span class="history-icon"><DeskIcon name="monitor" :size="19"/></span>
              <span class="history-info">
                <span class="history-device">{{ item.deviceId }}</span>
                <span class="history-meta">{{ formatTime(item.lastConnected) }} · {{ $t('history.connectCount', { count: item.connectCount || 1 }) }}</span>
              </span>
              <DeskIcon class="open-icon" name="open" :size="16"/>
            </button>
            <div class="history-actions">
              <button v-if="authState.isLoggedIn" class="icon-btn" :aria-pressed="isFavorite(item.deviceId)" :title="isFavorite(item.deviceId) ? $t('devices.removeFavorite') : $t('devices.addFavorite')" @click="toggleFavorite(item.deviceId)">
                <DeskIcon name="star" :size="16"/>
              </button>
              <button class="icon-btn danger" :title="$t('history.delete')" :aria-label="t('history.delete')+' '+item.deviceId" @click="deleteHistory(item.deviceId)"><DeskIcon name="delete" :size="16"/></button>
            </div>
          </div>
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { computed, ref, inject, nextTick, onMounted, onUnmounted, watch } from 'vue'
import DeskIcon from '../components/DeskIcon.vue'
import { accessEndpoint, browserAccess, secureEndpoint, sessionTicket, accountTicket, trustedTicket } from '../api/deviceAccess.js'
import { useCredentialScope } from '../utils/useCredentialScope.js'
import { useDevicePresence } from '../utils/useDevicePresence.js'
import { useI18n } from 'vue-i18n'
import { ConnectionHistory } from '../../js/storage/connection-history.js'
import { userApi } from '../api/userApi'
import { userSync } from '../api/userSync'
import { openRemoteSession } from '../utils/remoteLauncher'
import { lanAddress, privateIPv4, requestLan } from '../../js/protocol/lan-access.js'
import { startLanPair, useLanTrust } from '../../js/protocol/lan-pairing.js'
import { allowsRole, trustedKey, loadTrust, saveTrust, forgetTrust, validCloudTrust } from '../utils/trustedDevice.js'
import { useBrowserTrust } from '../utils/useBrowserTrust.js'

const { t, locale } = useI18n()
const showToast = inject('showToast')
const authState = inject('authState')

const serverUrl = ref(userApi.getServerUrl())
const method = ref('code')
const role = ref('control')
const lanHost = ref('')
const lanMode = ref('code')
const lanReview = ref(null)
const needsSecret = computed(() => ['code','password'].includes(method.value) || method.value === 'lan' && lanMode.value === 'code')
let confirmReview
function reviewLocal(data) {
  lanReview.value = data
  return new Promise(resolve => { confirmReview = resolve })
}
function resolveReview(accepted) {
  confirmReview?.(accepted)
  confirmReview = null
  lanReview.value = null
}
const visitor = ref('QuickDesk Web')
let suggestAccess = true
const waiting = ref(0)
const trustDays = ref(0)
const storageAvailable = !!globalThis.crypto?.subtle && !!globalThis.indexedDB
const trustKey = () => trustedKey(serverUrl.value, deviceId.value, authState.isLoggedIn ? authState.userInfo?.id : undefined)
const { rows: trusts, refresh: refreshTrusts } = useBrowserTrust(authState, () => serverUrl.value)
const savedTrusts = computed(() => [...trusts.value.values()].filter(row => row.role))
const currentTrust = computed(() => trusts.value.get(deviceId.value))
function trustLabel(item) {
  if (!item.role) return t('errors.TRUST_INVALID')
  const permission = item.role === 'control' ? 'access.control' : item.role === 'file' ? 'connect.files' : 'connect.viewOnly'
  return t('access.grant', { role: t(permission), expires: new Date(item.expiresAt).toLocaleString(locale.value) })
}
function selectTrust(item, explicit = true) {
  if (connecting.value || !item.role || trusts.value.get(item.deviceId) !== item) return
  deviceId.value = item.deviceId
  if (explicit) suggestAccess = false
  if (!allowsRole(item.role, role.value)) role.value = item.role
  method.value = 'trusted'
  nextTick(focusCredential)
}
const localKey = () => trustedKey(lanAddress(lanHost.value), 'lan/'+role.value, authState.userInfo?.id)
async function revokeLocal() {
  if (connecting.value || !window.confirm(t('access.confirmRevoke',{ address:lanHost.value }))) return
  const request = scope.begin()
  connecting.value = true
  errorMsg.value = ''
  try {
    const key = localKey()
    const trust = await loadTrust(key)
    if (!request.current()) return
    const confirmed = await useLanTrust(lanHost.value,trust,role.value,request.signal,{revoke:true}).catch(() => false)
    if (!request.current()) return
    await forgetTrust(key)
    if (!request.current()) return
    if (confirmed) showToast(t('access.revokedLocal'),'success')
    else errorMsg.value = t('access.offlineLocal')
  } catch (error) {
    if (request.current()) errorMsg.value = errorForCode(error.message,t('errors.TRUST_STORAGE'))
  } finally { connecting.value = false }
}
async function forget() {
  try {
    await forgetTrust(trustKey())
    await refreshTrusts()
    method.value = 'code'
    showToast(t('access.forgotten'), 'info')
  } catch { errorMsg.value = t('errors.TRUST_STORAGE') }
}
const customServer = ref(false)
const hostName = computed(() => { try { return new URL(serverUrl.value).host } catch { return '—' } })
const deviceId = ref('')
const validDevice = computed(() => /^\d{9}$/.test(deviceId.value))
// Keep a single input mounted while the user types an IP address, including
// the remaining digits of its final octet and an optional port. No I/O here.
const target = computed({
  get: () => method.value === 'lan' ? lanHost.value : deviceId.value,
  set(value) {
    const address = /^(?:wss?:\/\/)?([\d.]+)(?::\d*)?\/?$/.exec(value)
    if (address && privateIPv4(address[1])) {
      method.value = 'lan'
      deviceId.value = ''
    } else if (method.value === 'lan' && /^\d{9}$/.test(value)) {
      method.value = 'code'
      lanHost.value = ''
    }
    if (method.value === 'lan') lanHost.value = value
    else deviceId.value = value
  }
})
const accessCode = ref('')
const accessCodeInput = ref(null)
const visitorInput = ref(null)
const connectButton = ref(null)
function focusCredential() {
  const target = accessCodeInput.value || visitorInput.value || connectButton.value
  target?.focus()
}
const history = ref(ConnectionHistory.getAll())
const favorites = ref([])
const connecting = ref(false)
const errorMsg = ref('')
const scope = useCredentialScope(() => {
  connecting.value = false
  if (!authState.isLoggedIn || authState.userInfo?.id !== userApi.getUserInfo()?.id ||
      serverUrl.value !== userApi.getServerUrl()) accessCode.value = ''
})
watch([deviceId, accessCode, serverUrl, method, role, lanHost, lanMode], scope.cancel, { flush: 'sync' })
watch([method,lanMode], () => { accessCode.value = errorMsg.value = ''; trustDays.value = 0 }, { flush: 'sync' })
watch([deviceId, serverUrl, lanHost], ([, server, host], [oldId, oldServer, oldHost]) => {
  accessCode.value = errorMsg.value = ''
  // Keep a choice made before entering the ID. Reset it when leaving a
  // complete target, changing servers or switching to/from a LAN address.
  if (!/^\d{9}$/.test(oldId) && server === oldServer && host === oldHost) return
  if (method.value === 'trusted' || method.value === 'account') method.value = 'code'
  suggestAccess = true
}, {flush:'sync'})
watch([role,accessCode], () => { errorMsg.value = '' })
watch([() => authState.isLoggedIn, () => authState.userInfo?.id], () => {
  accessCode.value = ''
  if (method.value === 'account' || method.value === 'trusted') method.value = 'code'
  suggestAccess = true
}, { flush: 'sync' })

// Only a recent snapshot of the active account can suggest account access.
// Selecting a method never starts a connection or fetches an access code.
const owner = computed(() => validDevice.value && method.value !== 'lan' &&
  authState.isLoggedIn && authState.userInfo?.id === userApi.getUserInfo()?.id &&
  serverUrl.value === userApi.getServerUrl() && secureEndpoint(serverUrl.value) &&
  authState.userInfo?.id)
const presence = useDevicePresence(owner)
const devices = ref([])
function updateDevices() {
  devices.value = owner.value ? userSync.getDevices() : []
}
watch([owner, deviceId], () => {
  updateDevices()
  if (owner.value) userSync.refreshDevices({ ifStale: true })
})
const owned = computed(() => owner.value && presence.value !== 'unknown' &&
  devices.value.some(row => row.device_id === deviceId.value && row.online === true && row.logged_in === true))

function suggestMethod() {
  if (!suggestAccess || connecting.value || accessCode.value ||
      !['code', 'account', 'trusted'].includes(method.value)) return
  if (owned.value) {
    method.value = 'account'
  } else if (currentTrust.value?.role) {
    selectTrust(currentTrust.value, false)
  } else {
    method.value = 'code'
  }
}
watch([owned, currentTrust, deviceId], suggestMethod)

async function share() {
  if (!secureEndpoint(serverUrl.value)) { errorMsg.value = t('settings.signalingServerMustUseWss'); return }
  const link = new URL(window.location.pathname, window.location.origin)
  link.searchParams.set('device', deviceId.value)
  link.searchParams.set('server', serverUrl.value)
  link.hash = '/remote'
  try {
    await navigator.clipboard.writeText(link.href)
    showToast(t('access.copied'), 'success')
  } catch { window.prompt(t('access.share'), link.href) }
}

function saveServerUrl() {
  const url = serverUrl.value.trim()
  if (authState.isLoggedIn && url !== userApi.getServerUrl()) {
    errorMsg.value = t('access.switchServer')
    return false
  }
  if (!secureEndpoint(url)) {
    errorMsg.value = t('settings.signalingServerMustUseWss')
    return false
  }
  localStorage.setItem('quickdesk_signaling_url', url)
  userApi.setBaseUrl(url)
  return true
}

// §2.18 / §2.6: verify first, then open remote.html with the one-shot
// signal_token. The plaintext access_code is handed off via sessionStorage
// (see utils/remoteLauncher.js).
async function connect() {
  if (connecting.value) return
  errorMsg.value = ''
  if (method.value !== 'lan' && /^QD[LT]1-/.test(accessCode.value)) {
    errorMsg.value = t('errors.RESERVED_CODE')
    return
  }
  if (method.value !== 'lan' && !validDevice.value) {
    errorMsg.value = t('access.targetHint')
    return
  }
  if (method.value === 'lan' && !lanHost.value) {
    errorMsg.value = t('errors.LAN_ADDRESS')
    return
  }
  if ((needsSecret.value && !accessCode.value) || (method.value === 'manual' && !visitor.value.trim())) {
    errorMsg.value = t('access.required')
    focusCredential()
    return
  }
  if (method.value !== 'lan' && !saveServerUrl()) {
    return
  }
  // A rejection or a temporary outage must leave the chosen method intact.
  suggestAccess = false
  connecting.value = true
  const request = scope.begin()
  const id = deviceId.value
  const credential = accessCode.value
  const report = method.value === 'lan' ? null : userSync.trackConnection(id)
  try {
    const mode = role.value
    if (method.value === 'lan') {
      const key = localKey()
      let grant
      if (lanMode.value === 'pair') {
        grant = await startLanPair(lanHost.value,{role:mode, days:trustDays.value, review:reviewLocal},request.signal)
        if (grant.trust && request.current()) {
          try { await saveTrust(key,grant.trust) }
          catch { showToast(t('errors.TRUST_STORAGE'),'error') }
          delete grant.trust
        }
      } else if (lanMode.value === 'trusted') {
        const trust = await loadTrust(key)
        if (!request.current()) return
        grant = await useLanTrust(lanHost.value,trust,mode,request.signal)
      } else grant = await requestLan(lanHost.value,credential,request.signal)
      if (!request.current()) return
      const opened = openRemoteSession({ ...grant, role:mode, separateWindow:true, allowSameTab:true })
      accessCode.value = ''
      if (!opened) errorMsg.value = t('wall.controlError')
      return
    }
    if (method.value === 'account') {
      const grant = await accountTicket(userApi,id,mode,request.signal)
      if (request.current() && !openRemoteSession({ deviceId:id, ...grant, role:mode, report, separateWindow:true, allowSameTab:true }))
        errorMsg.value = t('wall.controlError')
      return
    }
    if (method.value !== 'code') {
      const server = serverUrl.value
      const key = trustKey()
      let ticket
      if (method.value === 'trusted') {
        ticket = await trustedTicket(userApi, id, key, mode, request.signal)
      } else {
        const manual = method.value === 'manual'
        const result = manual
          ? await browserAccess(userApi, id, key, request.signal).manual(
              { role:mode, name:visitor.value.trim(), trustDays:trustDays.value },
              request.signal, n => { waiting.value = n })
          : await accessEndpoint(server, id).password(credential, mode, request.signal)
        if (!request.current()) return
        ticket = sessionTicket(result, mode)
        if (manual && trustDays.value && validCloudTrust(result.trust) && result.trust.role === mode) {
          try {
            await saveTrust(key, result.trust)
            await refreshTrusts()
          } catch { showToast(t('errors.TRUST_STORAGE'),'error') }
        }
      }
      if (!request.current()) return
      const opened = openRemoteSession({ deviceId: id, ...ticket, role: mode, report, separateWindow: true, allowSameTab: true })
      if (method.value === 'manual' && allowsRole(currentTrust.value?.role, mode)) method.value = 'trusted'
      accessCode.value = ''
      if (!opened) errorMsg.value = t('wall.controlError')
      return
    }
    const v = await userApi.verifyAccessCode(id, credential, { signal: request.signal })
    if (!request.current()) return
    if (!v.ok) {
      report(v.code)
      errorMsg.value = errorForCode(v.code, v.error, v.retryAfter)
      showToast(errorMsg.value, 'error')
      return
    }
    const signalToken = v.data?.signal_token
    if (!signalToken) {
      errorMsg.value = t('toast.networkError')
      return
    }
    // OS metadata is optional; do not block a verified connection on an account lookup.
    const device = userSync.getDevices().find(d => d.device_id === id)
    const remoteOs = device?.os || ''
    const opened = openRemoteSession({
      deviceId: id,
      signalToken,
      report,
      accessCode: credential,
      remoteOs,
      role: ['view', 'file'].includes(mode) ? mode : 'control',
      separateWindow: true,
      inviteRole: v.data?.invite_role,
    })
    if (credential.startsWith('QDI1-')) accessCode.value = ''
    if (!opened) { errorMsg.value = t('wall.controlError'); return }
    showToast(t('connect.connecting', { deviceId: deviceId.value }), 'info')
  } catch (error) {
    if (request.current()) {
      report?.(error.message)
      errorMsg.value = errorForCode(error.message, t('toast.networkError'))
    }
  } finally {
    resolveReview(false)
    waiting.value = 0
    connecting.value = false
  }
}

function errorForCode(code, fallback, retryAfter) {
  // §2.10 / §2.15: TOO_MANY_ATTEMPTS carries Retry-After seconds.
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

function fillFromHistory(item) {
  if (connecting.value) return
  method.value = 'code'
  deviceId.value = item.deviceId
  serverUrl.value = item.serverUrl || userApi.getServerUrl()
  customServer.value = serverUrl.value !== userApi.getServerUrl()
  accessCode.value = ''
  suggestAccess = true
  suggestMethod()
  nextTick(focusCredential)
  showToast(t('history.filled',{id:item.deviceId}),'info')
}

function deleteHistory(id) {
  ConnectionHistory.remove(id)
  history.value = ConnectionHistory.getAll()
  showToast(t('history.deleted'), 'info')
}

function isFavorite(id) { return favorites.value.some(f => f.device_id === id) }

async function toggleFavorite(id) {
  if (isFavorite(id)) {
    await userApi.removeFavorite(id)
  } else {
    await userApi.addFavorite(id, '', method.value === 'code' && id === deviceId.value && !/^QD[ILT]1-/.test(accessCode.value) ? accessCode.value : '')
  }
  await loadFavorites()
  history.value = ConnectionHistory.getAll()
}

async function loadFavorites() {
  if (!authState.isLoggedIn) return
  // Prefer realtime cache; fall back to HTTP if empty.
  const cached = userSync.getFavorites()
  if (cached.length) { favorites.value = cached; return }
  const r = await userApi.fetchFavorites()
  if (r.ok && r.data) favorites.value = Array.isArray(r.data.items) ? r.data.items : []
}

function formatTime(ts) {
  if (!ts) return ''
  const diff = Date.now() - new Date(ts).getTime()
  const min = Math.floor(diff / 60000)
  if (min < 1) return t('time.justNow')
  if (min < 60) return t('time.minutesAgo', { n: min })
  const hr = Math.floor(min / 60)
  if (hr < 24) return t('time.hoursAgo', { n: hr })
  return t('time.daysAgo', { n: Math.floor(hr / 24) })
}

function onMessage(e) {
  if (e.origin !== window.location.origin || e.data?.type !== 'quickdesk-connected') return
  const { deviceId: id, serverUrl: srv } = e.data
  if (typeof id !== 'string' || !secureEndpoint(srv)) return
  if (!e.data.saved) ConnectionHistory.save(id, srv)
  history.value = ConnectionHistory.getAll()
}

function onFavoritesChanged(e) {
  favorites.value = e.detail.favorites.slice()
}

// Apply URL params (for direct links). We parse `server` and `device` as
// before. Additionally, if a `code` query parameter is present we
// pre-fill the access code input (simple behavior for testing).
// Note: keeping `code` in the URL is discouraged for production.
const params = new URLSearchParams(window.location.search)
if (params.get('server')) {
  customServer.value = params.get('server') !== serverUrl.value
  serverUrl.value = params.get('server')
}
if (params.get('device')) target.value = params.get('device').trim()
const code = params.get('code')
if (params.has('code')) {
  params.delete('code')
  const url = new URL(window.location.href)
  url.searchParams.delete('code')
  window.history.replaceState(window.history.state, '', url)
  if (method.value === 'code' && code && !/^QD[ILT]1-/.test(code)) accessCode.value = code
}

onMounted(() => {
  window.addEventListener('message', onMessage)
  loadFavorites()
  userSync.addEventListener('snapshot', updateDevices)
  userSync.addEventListener('devices-changed', updateDevices)
  userSync.addEventListener('favorites-changed', onFavoritesChanged)
})
onUnmounted(() => {
  window.removeEventListener('message', onMessage)
  userSync.removeEventListener('snapshot', updateDevices)
  userSync.removeEventListener('devices-changed', updateDevices)
  userSync.removeEventListener('favorites-changed', onFavoritesChanged)
})
</script>

<style scoped>
.connect-grid {
  display:grid; grid-template-columns:minmax(0,1fr) minmax(0,1fr); gap:20px; max-width:1150px;
  --action:#91c2ff; --muted:#b6c2d6;
}
.connect-grid .card { min-width:0; margin:0; background:#1c2843; border-color:#34425e; }
.connect-grid .form-group label, .access-options label, .endpoint, .connect-grid .hint {
  color:var(--muted); font-size:13px;
}
.connect-grid .form-input {
  min-width:0; background:#121c32; border-color:#384965; color:#f4f8ff; min-height:42px;
}
.connect-grid .form-input::placeholder { color:#8997af; }
.connect-grid .form-input:hover { border-color:#657895; }
.connect-grid .form-input:focus { border-color:#76b2ff; box-shadow:0 0 0 3px #5e9dff29; }
.connect-grid :is(button,summary):focus-visible { outline:2px solid #9dcdff; outline-offset:2px; }
.connect-grid .btn-primary { background:#296ad4; color:white; min-height:42px; }
.connect-grid .btn-primary:hover { background:#3277e4; opacity:1; }
.connect-grid .hint { margin-top:7px; line-height:1.55; }
.connect-grid .hint.error {
  display:flex; align-items:center; gap:8px; margin-bottom:12px; padding:10px; border-radius:7px;
  color:#ffb3b8; background:#ff707416; overflow-wrap:anywhere;
}
.hint svg, .endpoint svg { flex:none; }
.device-label, .share, .endpoint summary, .card-title, .history-item, .history-fill, .history-actions,
.history-icon, .icon-btn { display:flex; align-items:center; }
.device-label { justify-content:space-between; gap:8px; margin-bottom:7px; flex-wrap:wrap; }
.connect-grid .device-label label { margin:0; }
.share, .icon-btn, .history-fill { border:0; cursor:pointer; padding:0; background:none; font:inherit; }
.share { color:var(--action); gap:5px; font-size:13px; white-space:nowrap; }
.share:hover { color:#cde4ff; }
#device-id { font-size:16px; letter-spacing:0.08em; font-variant-numeric:tabular-nums; }
#device-id::placeholder { font-size:14px; letter-spacing:normal; }
.access-options { display:grid; grid-template-columns:minmax(0, 3fr) minmax(0, 2fr); gap:12px; margin-bottom:16px; }
.access-options select, .trust-choice select, .endpoint input { margin-top:7px; }
.endpoint { margin-top:16px; overflow-wrap:anywhere; }
.endpoint summary { cursor:pointer; gap:6px; list-style:none; }
.endpoint summary::-webkit-details-marker { display:none; }
.endpoint summary:hover { color:#eef5ff; }
.endpoint:not([open]) svg { transform:rotate(-90deg); }
.trust-choice { margin-top:14px; }
.local-review { margin:14px 0 8px; border-radius:10px; padding:14px; font-size:13px; line-height:1.55; background:#121c32; }
.local-review strong { display:block; letter-spacing:2px; color:#a5ddff; text-align:center; margin:12px 0; font:600 22px monospace; }
.card-title { gap:9px; }
.card-title svg { color:var(--action); }
.card-title span { padding:2px 8px; border-radius:10px; font-size:12px; color:#b4c4df; background:#ffffff0d; }
.history-list { max-height:462px; overflow-y:auto; scrollbar-width:thin; padding:3px; margin:-3px; }
.history-list.saved-trusts { max-height:180px; margin-bottom:18px; }
.history-item { padding:6px 4px; gap:6px; border-radius:8px; }
.history-item + .history-item { border-top:1px solid #f2f5ff0d; }
.history-item:hover, .history-item:focus-within { background:#799de014; }
.history-fill { text-align:left; gap:12px; flex:1; min-width:0; border-radius:6px; padding:7px 3px; }
.history-icon { flex:none; justify-content:center; width:38px; height:38px; color:var(--action); border-radius:9px; background:#649fff1c; }
.history-info { flex:1; min-width:0; }
.history-device, .history-meta { display:block; text-overflow:ellipsis; white-space:nowrap; overflow:hidden; }
.history-device { font:600 15px Consolas,monospace; color:#ecf3ff; letter-spacing:.04em; }
.history-meta { margin-top:4px; font-size:12px; color:var(--muted); }
.open-icon { color:#96aed1; flex:none; }
.history-fill:hover :is(.open-icon,.history-device) { color:var(--action); }
.history-actions { gap:2px; }
.icon-btn { justify-content:center; width:34px; height:34px; border-radius:6px; color:#96a7c4; }
.icon-btn[aria-pressed=true] svg { color:#f5cb68; fill:#f5cb68; }
.icon-btn:hover { background:#ffffff14; color:white; }
.icon-btn.danger:hover, .icon-btn.danger:focus-visible { background:#ff707419; color:#ffabb0; }
@media (max-width:980px) {
  .connect-grid { grid-template-columns:minmax(0,1fr); }
}
@media(max-width:600px) {
  .access-options { gap:8px; }
  .connect-grid { gap:14px; }
  .connect-grid .card { padding:16px; }
  .connect-grid .form-input { padding:9px; }
  .history-fill { gap:8px; }
  .history-item { gap:4px; padding:4px 0; }
  .icon-btn { width:40px; height:40px; }
}
@media(max-width:365px) {
  .access-options { grid-template-columns:minmax(0,1fr); }
  .history-icon { display:none; }
}
</style>
