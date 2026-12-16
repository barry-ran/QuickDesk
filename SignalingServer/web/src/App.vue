<template>
  <el-config-provider :locale="locale === 'zh-CN' ? zhElement : enElement">
    <router-view v-if="isLogin" />
    <div v-else class="console-layout" :class="{ 'nav-open': menuOpen }" @keydown.esc="closeNav">
      <button v-if="menuOpen" class="nav-mask" :aria-label="t('ops.closeMenu')" @click="closeNav" />
      <aside id="admin-nav" class="console-nav" :aria-label="t('nav.adminPanel')">
        <div class="nav-brand">
          <span class="brand-mark"><el-icon><Monitor /></el-icon></span>
          <strong :title="siteName">{{ siteName }}</strong>
          <el-button class="mobile-toggle" text :icon="Close" :aria-label="t('ops.closeMenu')" @click="closeNav" />
        </div>
        <nav>
          <section v-for="group in groups" :key="group.key" class="nav-section">
            <div class="nav-group-label">{{ t('ops.' + group.key) }}</div>
            <router-link v-for="[path, label, icon] in group.items" :key="path" :to="path"
              :class="{ selected: activePath === path }" :aria-current="activePath === path ? 'page' : undefined"
              @click="closeNav">
              <el-icon><component :is="icon" /></el-icon>
              <span>{{ t('nav.' + label) }}</span>
            </router-link>
          </section>
        </nav>
        <footer>
          <button class="session-exit" @click="signOut">
            <el-icon><SwitchButton /></el-icon>{{ t('nav.logout') }}
          </button>
        </footer>
      </aside>

      <section class="console-body" :inert="menuOpen || undefined">
        <header class="console-header">
          <el-button text class="mobile-toggle" :icon="Menu" aria-controls="admin-nav"
            :aria-expanded="menuOpen" :aria-label="t('ops.openMenu')" @click="openNav" />
          <span class="compact-brand">{{ siteName }}</span>
          <span class="breadcrumb">
            {{ t('nav.adminPanel') }} <el-icon><ArrowRight /></el-icon>
            <strong>{{ t('ops.' + activeGroup) }}</strong>
          </span>
          <div class="session-tools">
            <el-dropdown trigger="click" @command="setLocale">
              <button class="header-control" :aria-label="t('ops.language')">
                <el-icon><Connection /></el-icon>{{ locale === 'zh-CN' ? '中文' : 'EN' }}<el-icon><ArrowDown /></el-icon>
              </button>
              <template #dropdown>
                <el-dropdown-menu>
                  <el-dropdown-item command="zh-CN" :disabled="locale === 'zh-CN'">简体中文</el-dropdown-item>
                  <el-dropdown-item command="en-US" :disabled="locale === 'en-US'">English</el-dropdown-item>
                </el-dropdown-menu>
              </template>
            </el-dropdown>
            <el-dropdown trigger="click" @command="onAccount">
              <button class="header-control user-menu" :aria-label="t('ops.preferences')">
                <span class="nav-avatar">{{ adminName.slice(0, 1).toUpperCase() }}</span>
                <span class="nav-identity"><b>{{ adminName }}</b><small>{{ admin?.role === 'super_admin' ? t('ops.super') : t('ops.operator') }}</small></span>
                <el-icon><ArrowDown /></el-icon>
              </button>
              <template #dropdown>
                <el-dropdown-menu>
                  <el-dropdown-item command="account" :icon="User">{{ t('ops.preferences') }}</el-dropdown-item>
                  <el-dropdown-item command="logout" divided :icon="SwitchButton">{{ t('nav.logout') }}</el-dropdown-item>
                </el-dropdown-menu>
              </template>
            </el-dropdown>
          </div>
        </header>
        <main ref="main" class="app-main">
          <router-view :key="route.path" />
        </main>
      </section>
    </div>
  </el-config-provider>
</template>

<script setup>
import { computed, ref, watch, onMounted, onBeforeUnmount, nextTick } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useI18n } from 'vue-i18n'
import { ElMessageBox } from 'element-plus'
import zhElement from 'element-plus/es/locale/lang/zh-cn'
import enElement from 'element-plus/es/locale/lang/en'
import { DataLine, Monitor, Setting, User, UserFilled, SwitchButton, Tools, Connection, Folder, Document,
  Files, Link, Close, ArrowDown, ArrowRight, Menu } from '@element-plus/icons-vue'
import { useSettingsStore } from './stores/settings.js'
import { getAdminInfo, logout, onSessionEnded } from './api/auth.js'
import { setLocale } from './i18n'

const { t, locale } = useI18n()
const route = useRoute()
const router = useRouter()
const settings = useSettingsStore()
const siteName = computed(() => settings.siteName || 'QuickDesk')
const groups = [
  { key: 'monitor', items: [['/home', 'dashboard', DataLine]] },
  { key: 'assets', items: [['/devices','devices',Monitor], ['/device-groups','deviceGroups',Folder], ['/users','users',UserFilled]] },
  { key: 'operations', items: [['/audit-logs','auditLogs',Document], ['/system-logs','systemLogs',Files], ['/webhooks','webhooks',Link]] },
  { key: 'admin', items: [['/preset','preset',Setting], ['/settings','settings',Tools], ['/admin-users','adminUsers',User]] },
]
const activePath = computed(() => '/' + route.path.split('/')[1])
const activeGroup = computed(() => groups.find(g => g.items.some(([path]) => path === activePath.value))?.key || 'monitor')
const isLogin = computed(() => route.name === 'Login')
const admin = ref(getAdminInfo())
const adminName = computed(() => admin.value?.username || t('ops.operator'))
const menuOpen = ref(false)
const main = ref(null)
const narrow = window.matchMedia('(max-width: 830px)')

function closeNav() { menuOpen.value = false }
async function openNav() {
  menuOpen.value = true
  await nextTick()
  document.querySelector('#admin-nav .selected')?.focus()
}
function onAccount(cmd) {
  if (cmd === 'account') router.push('/admin-users')
  else signOut()
}
async function signOut() {
  try {
    await ElMessageBox.confirm(t('ops.confirmLogout'), t('nav.logout'), {
      confirmButtonText: t('nav.logout'), cancelButtonText: t('common.cancel')
    })
  } catch { return }
  await logout()
  router.replace('/login')
}
function updateIdentity() { admin.value = getAdminInfo() }
function handleStorage(event) {
  if (event.key === 'quickdesk_admin_info' || event.key === null) {
    // A tab cannot retain the previous operator's open forms after sign-out or an account switch.
    const id = admin.value?.id
    updateIdentity()
    if (id !== admin.value?.id) location.reload()
  }
}
watch(() => route.path, async (next, previous) => {
  if (previous === '/login' && next !== '/login') settings.loadSettings()
  closeNav()
  updateIdentity()
  await nextTick()
  if (main.value) main.value.scrollTop = 0
})
watch([locale, siteName, () => route.meta.title], () => {
  document.documentElement.lang = locale.value
  document.title = (route.meta.title ? t(route.meta.title) : t('nav.adminPanel')) + ' · ' + siteName.value
}, { immediate:true })
onMounted(() => {
  settings.loadSettings()
  narrow.addEventListener('change', closeNav)
  window.addEventListener('storage', handleStorage)
  window.addEventListener('admin-profile-changed', updateIdentity)
  onSessionEnded(() => { if (!isLogin.value) router.replace('/login') })
})
onBeforeUnmount(() => {
  narrow.removeEventListener('change', closeNav)
  window.removeEventListener('storage', handleStorage)
  window.removeEventListener('admin-profile-changed', updateIdentity)
  onSessionEnded(null)
})
</script>
