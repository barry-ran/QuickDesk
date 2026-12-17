<template>
  <div class="app-layout">
    <!-- Sidebar -->
    <nav class="nav-sidebar">
      <button type="button" class="nav-header" @click="onUserAreaClick" :aria-expanded="authState.isLoggedIn ? showUserMenu : showLogin">
        <template v-if="authState.isLoggedIn">
          <div class="user-avatar">{{ userInitial }}</div>
          <div class="user-info">
            <div class="user-name">{{ authState.userInfo?.username || 'User' }}</div>
            <div class="user-sub">QuickDesk</div>
          </div>
        </template>
        <template v-else>
          <div class="user-avatar-empty"><DeskIcon name="user" :size="21"/></div>
          <div class="user-info">
            <div class="user-name">QuickDesk</div>
            <div class="user-sub">{{ $t('user.clickToLogin') }}</div>
          </div>
        </template>
      </button>

      <div class="nav-items">
        <router-link v-for="item in navItems" :key="item.path" :to="item.path" class="nav-item" active-class="active">
          <DeskIcon class="nav-icon" :name="item.icon" :size="19"/>
          <span>{{ $t(item.label) }}</span>
        </router-link>
      </div>

      <div class="nav-footer">
        <select class="lang-select" :value="locale" @change="onLangChange">
          <option value="zh-CN">中文</option>
          <option value="en-US">English</option>
        </select>
      </div>
    </nav>

    <!-- Content -->
    <main class="content-area" :class="{ 'wall-area': $route.path === '/wall' }">
      <router-view />
    </main>

    <!-- Login Dialog -->
    <LoginDialog v-if="showLogin" @close="showLogin = false" @success="onLoginSuccess" />

    <!-- User Menu -->
    <div v-if="showUserMenu" class="user-menu-overlay" @click="showUserMenu = false">
      <div class="user-menu" :style="userMenuStyle" @click.stop>
        <router-link to="/account" class="menu-item" @click="showUserMenu = false">
          <DeskIcon name="settings"/> {{ $t('account.title') }}
        </router-link>
        <button class="menu-item danger" @click="onLogout">
          <DeskIcon name="logout"/> {{ $t('user.logout') }}
        </button>
      </div>
    </div>

    <!-- Toast -->
    <div v-if="toast.visible" role="status" :class="['toast', toast.type]">{{ toast.message }}</div>
  </div>
</template>

<script setup>
import { ref, computed, provide, onMounted, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import LoginDialog from './components/LoginDialog.vue'
import DeskIcon from './components/DeskIcon.vue'
import { userApi } from './api/userApi'
import { userSync } from './api/userSync'
import { onRemoteFailure } from './utils/remoteLauncher'
import { authState, updateAuthState } from './store/auth'

const { locale, t } = useI18n()
const router = useRouter()

const showLogin = ref(false)
const showUserMenu = ref(false)
const userMenuStyle = ref({})
const toast = ref({ visible: false, message: '', type: 'info' })
let toastTimer = null

const navItems = computed(() => {
  const items = [
    { path: '/remote', icon: 'monitor', label: 'nav.remote' },
    { path: '/devices', icon: 'devices', label: 'nav.devices' },
    { path: '/wall', icon: 'grid', label: 'wall.title' },
    { path: '/recordings', icon: 'record', label: 'nav.recordings' },
  ]
  if (authState.isLoggedIn) {
    items.push({ path: '/account', icon: 'user', label: 'nav.account' })
  }
  items.push(
    { path: '/settings', icon: 'settings', label: 'nav.settings' },
    { path: '/about', icon: 'info', label: 'nav.about' },
  )
  return items
})

const userInitial = computed(() => {
  const name = authState.userInfo?.username || 'U'
  return name.charAt(0).toUpperCase()
})

function onUserAreaClick(e) {
  if (authState.isLoggedIn) {
    const rect = e.currentTarget.getBoundingClientRect()
    userMenuStyle.value = { '--user-menu-left': rect.right + 4 + 'px', '--user-menu-top': rect.top + 'px' }
    showUserMenu.value = true
  } else {
    showLogin.value = true
  }
}

function onLoginSuccess() {
  showLogin.value = false
  updateAuthState()
  showToast(t('user.loginSuccess'), 'success')
  // Fetch features for SMS toggle
  fetchFeatures()
  // Start real-time device/favorite sync
  userSync.start()
}

async function onLogout() {
  showUserMenu.value = false
  // Stop sync first so we don't race the WebSocket against token clearing
  userSync.stop()
  await userApi.logout()
  updateAuthState()
  router.push('/remote')
  showToast(t('user.logoutSuccess'), 'info')
}

function onLangChange(e) {
  locale.value = e.target.value
  localStorage.setItem('quickdesk_lang', e.target.value)
}

async function fetchFeatures() {
  userApi.setBaseUrl(userApi.getServerUrl())
  const r = await userApi.fetchFeatures()
  if (r.ok && r.data) authState.smsEnabled = !!r.data.sms_enabled
}

async function restoreSession() {
  userApi.setBaseUrl(userApi.getServerUrl())
  fetchFeatures()

  // Session-ended callback (§2.15 T10): second 401 after refresh or
  // refresh token rejected → pop back to the login flow.
  userApi.onSessionEnded(() => {
    userSync.stop()
    updateAuthState()
    try { router.push('/remote') } catch { /* noop on first load */ }
    showLogin.value = true
    showToast(t('user.sessionExpired', 'Session expired, please sign in again.'), 'info')
  })

  // Handle ?access_token=&refresh_token= auto-login from Qt (new contract).
  // The legacy ?token= param is ignored — old tokens wouldn't be accepted
  // by the v1 server anyway.
  const params = new URLSearchParams(window.location.search)
  const accessTok  = params.get('access_token')
  const refreshTok = params.get('refresh_token')
  if (accessTok || refreshTok) {
    const clean = new URL(window.location.href)
    clean.searchParams.delete('access_token')
    clean.searchParams.delete('refresh_token')
    window.history.replaceState(window.history.state, '', clean)
  }
  if (accessTok) {
    userApi.adoptSession({ access_token: accessTok, refresh_token: refreshTok })
    updateAuthState()
  }

  if (!userApi.isLoggedIn()) return
  userApi.scheduleProactiveRefresh()
  const r = await userApi.fetchMe()
  if (r.ok && r.data) {
    localStorage.setItem('quickdesk_user_info', JSON.stringify({
      id: r.data.id, username: r.data.username, phone: r.data.phone, email: r.data.email,
    }))
    updateAuthState()
    userSync.start()
  } else {
    // fetchMe already called _sessionEnded() on terminal 401.
    updateAuthState()
  }
}

function showToast(message, type = 'info') {
  toast.value = { visible: true, message, type }
  clearTimeout(toastTimer)
  toastTimer = setTimeout(() => { toast.value.visible = false }, 3000)
}

// Provide showToast and showLogin to child components
provide('showToast', showToast)
provide('showLogin', () => { showLogin.value = true })
provide('authState', authState)

function onStorage(event) {
  if (event.key !== null && !['quickdesk_user_info', 'quickdesk_user_access_token', 'quickdesk_signaling_url'].includes(event.key)) {
    return
  }
  if (!authState.isLoggedIn || (userApi.getToken() && userApi.matchesServer(userApi.getServerUrl()) &&
      authState.userInfo?.id === userApi.getUserInfo()?.id)) {
    return
  }
  userApi.stopProactiveRefresh()
  userSync.stop()
  authState.isLoggedIn = false
  authState.userInfo = null
}

onMounted(() => {
  window.addEventListener('storage', onStorage)
  window.addEventListener('message', onRemoteFailure)
  restoreSession()
})
onBeforeUnmount(() => {
  window.removeEventListener('storage', onStorage)
  window.removeEventListener('message', onRemoteFailure)
  userSync.stop()
})
</script>

<style>
* { margin: 0; padding: 0; box-sizing: border-box; }

:root {
  --bg-primary: #1a1a2e;
  --bg-secondary: #16213e;
  --bg-card: #1e2a4a;
  --bg-input: #1a1a3e;
  --accent: #e94560;
  --accent-hover: #ff6b81;
  --text-primary: #eee;
  --text-secondary: #a0a0b0;
  --text-disabled: #555;
  --success: #4caf50;
  --warning: #ffc107;
  --error: #f44336;
  --border: rgba(255,255,255,0.1);
  --radius: 8px;
  --nav-width: 200px;
  --nav-bg: #0f1629;
}

body {
  font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
  background: var(--bg-primary);
  color: var(--text-primary);
  height: 100vh;
  overflow: hidden;
}

a { text-decoration: none; color: inherit; }

.app-layout {
  display: flex;
  height: 100vh;
  overflow: hidden;
}

/* Sidebar */
.nav-sidebar {
  width: var(--nav-width);
  background: var(--nav-bg);
  border-right: 1px solid var(--border);
  display: flex;
  flex-direction: column;
  flex-shrink: 0;
}

.nav-header {
  width: 100%; background: transparent; color: inherit; font: inherit;
  text-align: start; border: 0; cursor: pointer;
  padding: 20px 16px;
  border-bottom: 1px solid var(--border);
  display: flex;
  align-items: center;
  gap: 10px;
}

.user-avatar {
  width: 36px; height: 36px;
  border-radius: 50%;
  background: var(--accent);
  display: flex; align-items: center; justify-content: center;
  font-size: 16px; font-weight: 700; color: white;
  flex-shrink: 0;
}

.user-avatar-empty {
  width: 36px; height: 36px;
  border-radius: 50%;
  background: rgba(255,255,255,0.08);
  display: flex; align-items: center; justify-content: center;
  font-size: 18px; flex-shrink: 0;
}

.nav-sidebar :focus-visible, .menu-item:focus-visible { outline: 2px solid #86c6ff; outline-offset: -2px; }

.user-info { flex: 1; min-width: 0; }
.user-name { font-size: 14px; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.user-sub { font-size: 12px; color: var(--text-secondary); }

.nav-items { flex: 1; padding: 8px 0; }

.nav-item {
  display: flex; align-items: center; gap: 12px;
  padding: 12px 20px;
  font-size: 14px; color: var(--text-secondary);
  transition: background-color 0.15s, color 0.15s;
  border-left: 3px solid transparent;
  cursor: pointer;
}

.nav-item:hover { background: rgba(255,255,255,0.04); color: var(--text-primary); }
.nav-item.active { background: rgba(88,153,255,0.13); color: #95c6ff; border-left-color: #5b9ef8; }
.nav-icon { font-size: 18px; width: 24px; text-align: center; flex-shrink: 0; }

.nav-footer { padding: 12px 16px; border-top: 1px solid var(--border); }

.lang-select {
  width: 100%; padding: 4px 8px; font-size: 13px;
  background: var(--bg-card); color: var(--text-secondary);
  border: 1px solid var(--border); border-radius: 6px;
  outline: none; cursor: pointer;
}

/* Content */
.content-area { flex: 1; overflow-y: auto; padding: 32px 40px; }

.content-area.wall-area { min-width: 0; padding: 12px; }

/* User menu */
.user-menu-overlay { position: fixed; inset: 0; z-index: 200; }
.user-menu {
  position: fixed; z-index: 201;
  left: var(--user-menu-left); top: var(--user-menu-top);
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: 8px; padding: 4px; min-width: 160px;
  box-shadow: 0 4px 12px rgba(0,0,0,0.3);
}
.menu-item {
  display: flex; align-items: center; gap: 8px;
  padding: 10px 16px; font-size: 13px; cursor: pointer;
  border-radius: 6px; transition: background 0.15s;
  color: var(--text-primary);
}
.menu-item:hover { background: rgba(255,255,255,0.06); }
.menu-item.danger { border:0; background:none; width:100%; color:#ff98a7; }
.menu-item.danger:hover { background: rgba(244,67,54,0.1); }

/* Toast */
.toast {
  position: fixed; bottom: 24px; left: 50%;
  transform: translateX(-50%);
  padding: 10px 24px; border-radius: var(--radius);
  font-size: 14px; z-index: 10000; pointer-events: none;
  animation: slideUp 0.3s ease;
}
.toast.success { background: var(--success); color: white; }
.toast.error { background: var(--error); color: white; }
.toast.info { background: var(--bg-card); color: var(--text-primary); border: 1px solid var(--border); }

@keyframes slideUp {
  from { transform: translateX(-50%) translateY(20px); opacity: 0; }
  to { transform: translateX(-50%) translateY(0); opacity: 1; }
}

/* Shared card styles */
.card {
  background: var(--bg-card); border: 1px solid var(--border);
  border-radius: 12px; padding: 24px; margin-bottom: 20px;
}
.card-title { font-size: 16px; font-weight: 600; margin-bottom: 16px; }
.card-subtitle { font-size: 13px; color: var(--text-secondary); margin-bottom: 16px; }
.page-title { font-size: 24px; font-weight: 700; margin-bottom: 24px; }

/* Form */
.form-group { margin-bottom: 16px; }
.form-group label { display: block; font-size: 13px; color: var(--text-secondary); margin-bottom: 6px; }
.form-input {
  width: 100%; padding: 10px 14px;
  background: var(--bg-input); border: 1px solid var(--border);
  border-radius: var(--radius); color: var(--text-primary);
  font-size: 14px; outline: none; transition: border-color 0.2s;
}
.form-input:focus { border-color: var(--accent); }
.form-input::placeholder { color: var(--text-disabled); }

/* Buttons */
.btn {
  padding: 10px 20px; border: none; border-radius: var(--radius);
  font-size: 14px; font-weight: 600; cursor: pointer;
  transition: all 0.2s; display: inline-flex;
  align-items: center; justify-content: center; gap: 8px;
}
.btn:hover { opacity: 0.9; }
.btn:active { transform: scale(0.98); }
.btn:disabled { opacity: 0.4; cursor: not-allowed; transform: none; }
.btn-primary { background: var(--accent); color: white; }
.btn-secondary { background: rgba(255,255,255,0.08); color: var(--text-primary); }
.btn-sm { padding: 6px 14px; font-size: 13px; }
.btn-full { width: 100%; }

/* Empty state */
.empty-state { text-align: center; padding: 32px 16px; color: var(--text-secondary); }
.empty-icon { font-size: 32px; margin-bottom: 8px; opacity: 0.5; }
.empty-state p { font-size: 13px; }

/* Hint text */
.hint { font-size: 12px; color: var(--text-secondary); margin-top: 4px; }
.hint.error { color: var(--error); }
.hint.success { color: var(--success); }

@media (max-width: 600px) {
  .app-layout { flex-direction: column; }
  .nav-sidebar { width: 100%; border-right: 0; border-bottom: 1px solid var(--border); }
  .nav-header { padding: 8px 16px; }
  .nav-items { display: flex; overflow-x: auto; padding: 0; flex: none; scrollbar-width:none; }
  .nav-item {
    flex: 1 0 auto; flex-direction: column; white-space: nowrap; justify-content: center;
    padding: 8px 7px; gap: 5px; border-left: 0; border-bottom: 3px solid transparent; font-size: 12px;
  }
  .nav-item.active { border-bottom-color: #5b9ef8; }
  .nav-footer { display: none; }
  .user-menu { left: 8px; top: 60px; max-width: calc(100vw - 16px); }
  .content-area { min-height: 0; padding: 16px; }
}
</style>
