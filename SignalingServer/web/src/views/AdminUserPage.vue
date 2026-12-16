<template>
  <div class="admin-user-page">
    <div class="page-header">
      <h2>{{ t('adminUser.title') }}</h2>
      <el-button type="primary" :icon="Plus" :disabled="!canWrite || busy" @click="openEditor()">
        {{ t('adminUser.addAdmin') }}
      </el-button>
    </div>
    <el-alert v-if="loadFailed" type="error" :closable="false" :title="t('adminUser.loadFailed')" show-icon />
    <el-card v-if="me" class="personal" shadow="never">
      <div class="profile">
        <span class="identity"><el-icon><User /></el-icon></span>
        <div class="profile-body">
          <strong>{{ me.username }}</strong>
          <span class="dim">{{ t('adminAccounts.myAccount') }} · {{ roleLabel(me) }}</span>
        </div>
        <div class="security">
          <el-icon :class="me.totp_enabled ? 'positive' : 'dim'"><Lock /></el-icon>
          <span>{{ t('adminUser.totp') }} · {{ factorLabel(me) }}</span>
          <el-button :type="me.totp_enabled ? 'default' : 'primary'" plain :disabled="busy" @click="openFactor">
            {{ me.totp_enabled ? t('adminUser.totpDisable') : t('adminUser.totpSetup') }}
          </el-button>
        </div>
      </div>
    </el-card>

    <el-card shadow="never">
      <div class="account-tools">
        <div>
          <strong>{{ t('adminAccounts.list') }}</strong>
          <span class="dim">{{ t('pagination.total',{total:adminUsers.length}) }}</span>
        </div>
        <el-input v-model="search" clearable :prefix-icon="Search" :placeholder="t('adminAccounts.search')" />
        <el-button :icon="Refresh" :disabled="busy" @click="load">{{ t('common.refresh') }}</el-button>
      </div>
      <p v-if="!canWrite && me" class="dim">{{ t('adminAccounts.readOnly') }}</p>
      <el-table :data="filtered" row-key="id" v-loading="loading" :empty-text="t('common.noData')">
        <el-table-column :label="t('adminUser.username')" min-width="175">
          <template #default="{ row }">
            <strong>{{ row.username }}</strong>
            <el-tag v-if="row.id === me?.id" size="small" class="self">{{ t('adminAccounts.me') }}</el-tag>
            <div class="dim">{{ row.email || '—' }}</div>
          </template>
        </el-table-column>
        <el-table-column :label="t('adminUser.role')" min-width="127">
          <template #default="{ row }">
            <span>{{ roleLabel(row) }}</span>
            <div v-if="isLast(row)" class="dim">{{ t('adminAccounts.onlySuper') }}</div>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.status')" width="103">
          <template #default="{ row }">
            <el-tag :type="row.status ? 'success' : 'info'">{{ row.status ? t('common.enabled') : t('common.disabled') }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column :label="t('adminAccounts.factor')" min-width="104">
          <template #default="{ row }">
            <span :class="row.totp_enabled ? 'positive' : 'dim'">{{ factorLabel(row) }}</span>
          </template>
        </el-table-column>
        <el-table-column :label="t('adminUser.lastLogin')" min-width="162">
          <template #default="{ row }">
            <span>{{ formatDate(row.last_login) }}</span>
            <div class="dim">{{ t('adminUser.createdAt') }} · {{ formatDate(row.created_at,true) }}</div>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.operation')" width="142" fixed="right" align="right">
          <template #default="{ row }">
            <el-button type="primary" link :disabled="!canWrite || busy" @click="openEditor(row)">{{ t('common.edit') }}</el-button>
            <el-button type="danger" link :disabled="!canWrite || busy || isLast(row)" @click="remove(row)">{{ t('common.delete') }}</el-button>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <el-dialog v-model="factorVisible" :title="disabling ? t('adminUser.totpDisable') : t('adminUser.totpSetup')"
      width="430px" destroy-on-close :close-on-click-modal="false" @close="clearFactor">
      <p class="account-note">{{ t('adminAccounts.myAccount') }} · {{ me?.username }}</p>
      <p v-if="disabling">{{ t('adminUser.totpDisableConfirm') }}</p>
      <template v-else>
        <div class="qr">
          <p>{{ t('adminUser.totpScanQr') }}</p>
          <el-icon v-if="!secret && factorLoading" class="is-loading" :size="26"><Loading /></el-icon>
          <img v-if="qr" :src="qr" alt="TOTP QR" width="200" height="200"/>
        </div>
        <el-collapse v-if="secret">
          <el-collapse-item :title="t('adminUser.totpManualEntry')"><code>{{ secret }}</code></el-collapse-item>
        </el-collapse>
      </template>
      <el-form label-position="top" @submit.prevent="submitFactor">
        <el-form-item :label="t('adminUser.totpEnterCode')" :error="factorError">
          <el-input v-model.trim="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6"
            :disabled="factorLoading" placeholder="000000" @input="factorError = ''"/>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="factorVisible = false">{{ t('common.cancel') }}</el-button>
        <el-button :type="disabling ? 'warning' : 'primary'" @click="submitFactor" :disabled="!factorReady" :loading="factorLoading">
          {{ t('common.confirm') }}
        </el-button>
      </template>
    </el-dialog>

    <el-dialog v-model="editor" :title="editing ? t('adminUser.editAdmin') : t('adminUser.addAdmin')" width="480px"
      destroy-on-close :close-on-click-modal="false" @closed="form.password = ''">
      <el-form ref="formRef" :model="form" :rules="rules" label-position="top" @submit.prevent="save">
        <el-form-item :label="t('adminUser.username')" prop="username">
          <el-input v-model.trim="form.username" maxlength="50" autocomplete="off" />
        </el-form-item>
        <el-form-item :label="t('adminUser.password')" prop="password">
          <el-input v-model="form.password" type="password" autocomplete="new-password" show-password
            :placeholder="editing ? t('adminUser.passwordHint') : t('adminUser.passPlaceholder')" />
        </el-form-item>
        <el-form-item :label="t('adminUser.email')" prop="email">
          <el-input v-model.trim="form.email" autocomplete="off" :placeholder="t('adminUser.emailPlaceholder')" />
        </el-form-item>
        <el-form-item :label="t('adminUser.role')" prop="role">
          <el-select v-model="form.role" :disabled="protectedRow">
            <el-option :label="t('adminUser.roleAdmin')" value="admin" />
            <el-option :label="t('adminUser.roleSuperAdmin')" value="super_admin" />
          </el-select>
        </el-form-item>
        <el-form-item :label="t('common.status')" v-if="editing">
          <el-switch v-model="form.status" :disabled="protectedRow" :active-text="t('common.enabled')" :inactive-text="t('common.disabled')" />
        </el-form-item>
        <p v-if="protectedRow" class="dim">{{ t('adminAccounts.protected') }}</p>
        <p v-if="resetsAccess" class="account-note">{{ t('adminAccounts.resetsAccess') }}</p>
      </el-form>
      <template #footer>
        <el-button @click="editor = false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" @click="save" :loading="submitting" :disabled="!canWrite || loading">
          {{ editing ? t('common.save') : t('common.create') }}
        </el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Loading, Lock, Plus, Refresh, Search, User } from '@element-plus/icons-vue'
import QRCode from 'qrcode'
import { getAdminUsers, createAdminUser, updateAdminUser, deleteAdminUser, setup2FA, verify2FA, disable2FA } from '../api/admin.js'
import { getAdminInfo, getToken, removeToken, setAdminInfo } from '../api/auth.js'

const { t, locale } = useI18n()
const router = useRouter()
const loading = ref(false)
const submitting = ref(false)
const loadFailed = ref(false)
const adminUsers = ref([])
const search = ref('')
const currentID = ref(null)
const me = computed(() => adminUsers.value.find(row => row.id === currentID.value && row.status))
const canWrite = computed(() => me.value?.role === 'super_admin')
const enabledSupers = computed(() => adminUsers.value.filter(row => row.role === 'super_admin' && row.status))
const filtered = computed(() => {
  const q = search.value.trim().toLowerCase()
  return adminUsers.value.filter(row => !q || [row.username, row.email].some(s => s?.toLowerCase().includes(q)))
})
const editor = ref(false)
const formRef = ref(null)
const form = ref({})
const editing = computed(() => adminUsers.value.find(row => row.id === form.value.id))
const protectedRow = computed(() => !!editing.value && isLast(editing.value))
const resetsAccess = computed(() => !!editing.value &&
  (!!form.value.password || form.value.role !== editing.value.role || !form.value.status))
const rules = computed(() => ({
  username: [
    { required:true, message:t('adminUser.usernameRequired'), trigger:'blur' },
    { min:3, max:50, message:t('adminUser.usernameLength'), trigger:'blur' },
  ],
  password: [
    { required:!editing.value, message:t('adminUser.passRequired'), trigger:'blur' },
    { min:6, message:t('adminUser.passLength'), trigger:'blur' },
    { validator:(_rule, value, done) => done(new TextEncoder().encode(value).length > 72
      ? new Error(t('adminAccounts.longPassword')) : undefined), trigger:'blur' },
  ],
  email: [{ type:'email', message:t('adminAccounts.invalidEmail'), trigger:'blur' }],
  role: [{ required:true, message:t('adminUser.roleRequired'), trigger:'change' }],
}))

const factorVisible = ref(false)
const disabling = ref(false)
const factorLoading = ref(false)
const busy = computed(() => loading.value || submitting.value || factorLoading.value)
const secret = ref('')
const qr = ref('')
const code = ref('')
const factorError = ref('')
const factorReady = computed(() => !factorLoading.value && (disabling.value || !!secret.value) && /^\d{6}$/.test(code.value))
let active = true
let factorVersion = 0
const originalID = getAdminInfo()?.id
function signedIn() {
  return active && !!getToken() && getAdminInfo()?.id === (currentID.value ?? originalID)
}
function isLast(row) {
  return enabledSupers.value.length === 1 && enabledSupers.value[0].id === row.id
}
function roleLabel(row) {
  return t(row.role === 'super_admin' ? 'adminUser.roleSuperAdmin' : 'adminUser.roleAdmin')
}
function factorLabel(row) {
  return t(row.totp_enabled ? 'adminUser.totpEnabled' : 'adminUser.totpDisabled')
}
function formatDate(value, short = false) {
  const date = new Date(value)
  if (!value || isNaN(date.getTime()) || date.getUTCFullYear() < 2) return '—'
  return new Intl.DateTimeFormat(locale.value, { dateStyle:'medium', timeStyle:short ? undefined : 'short' }).format(date)
}
function message(error) {
  const labels = {
    LAST_SUPER_ADMIN:'protected', FORBIDDEN:'readOnly', CONFLICT:'duplicate',
    TOTP_ALREADY_ENABLED:'factorChanged', TOTP_STATE_CHANGED:'factorChanged',
    TOTP_INVALID:'wrongCode', ACCOUNT_DISABLED:'disabled',
  }
  return t('adminAccounts.' + (labels[error?.code] || 'operationFailed'))
}
async function load() {
  if (!signedIn() || loading.value) return
  loading.value = true
  loadFailed.value = false
  try {
    const data = await getAdminUsers()
    if (!signedIn()) return
    const id = data.current_admin_id || originalID
    adminUsers.value = data.items || data.users || []
    currentID.value = id
    if (me.value) {
      setAdminInfo(me.value)
      window.dispatchEvent(new Event('admin-profile-changed'))
    }
  } catch {
    if (!signedIn()) return
    adminUsers.value = []
    loadFailed.value = true
  } finally { loading.value = false }
}

function openEditor(row) {
  if (!canWrite.value || busy.value) return
  form.value = {
    id:row?.id, username:row?.username || '', password:'', email:row?.email || '',
    role:row?.role || 'admin', status:row?.status ?? true,
  }
  editor.value = true
}
async function confirm(text, title) {
  try {
    await ElMessageBox.confirm(text, title, {
      confirmButtonText:t('common.confirm'), cancelButtonText:t('common.cancel'), type:'warning',
    })
    return true
  } catch { return false }
}
function finishSession() {
  removeToken()
  window.dispatchEvent(new Event('admin-profile-changed'))
  ElMessage.info(t('adminAccounts.signInAgain'))
  router.replace('/login')
}
async function save() {
  if (!editor.value || !canWrite.value || busy.value || !signedIn()) return
  submitting.value = true
  try {
    if (!await formRef.value.validate().catch(() => false)) return
    const {id, username, password, email, role, status} = form.value
    const self = id === currentID.value && resetsAccess.value
    if (self && !await confirm(t('adminAccounts.confirmSelf'), t('common.tip'))) return
    if (!editor.value || !signedIn()) return
    if (id) {
      const changes = {}
      for (const [key, value] of Object.entries({username,email,role,status})) {
        if (editing.value[key] !== value) changes[key] = value
      }
      if (password) changes.password = password
      if (Object.keys(changes).length) await updateAdminUser(id,changes)
    } else {
      await createAdminUser({username,password,email,role})
    }
    if (!signedIn()) return
    editor.value = false
    if (self) return finishSession()
    ElMessage.success(t(id ? 'adminUser.updated' : 'adminUser.created'))
    await load()
  } catch (error) {
    if (!signedIn()) return
    ElMessage.error(message(error))
    if (['FORBIDDEN','LAST_SUPER_ADMIN','NOT_FOUND'].includes(error.code)) {
      editor.value = false
      await load()
    }
  } finally { submitting.value = false }
}

async function remove(row) {
  if (!canWrite.value || isLast(row) || busy.value || !signedIn()) return
  const self = row.id === currentID.value
  const text = t('adminUser.confirmDelete',{name:row.username}) + (self ? ' ' + t('adminAccounts.confirmSelf') : '')
  if (!await confirm(text,t('adminUser.confirmDeleteTitle')) || !signedIn()) return
  submitting.value = true
  try {
    await deleteAdminUser(row.id)
    if (!signedIn()) return
    if (self) return finishSession()
    ElMessage.success(t('adminUser.deleted'))
  } catch (error) {
    if (signedIn()) ElMessage.error(message(error))
  } finally { submitting.value = false }
  await load()
}

function clearFactor() {
  ++factorVersion
  factorLoading.value = false
  code.value = qr.value = secret.value = factorError.value = ''
}
async function openFactor() {
  if (!signedIn() || busy.value || !me.value) return
  clearFactor()
  const version = factorVersion
  disabling.value = !!me.value.totp_enabled
  factorVisible.value = true
  if (disabling.value) return
  factorLoading.value = true
  try {
    const data = await setup2FA()
    if (!signedIn() || version !== factorVersion) return
    if (!data.secret) throw new Error()
    secret.value = data.secret
    const uri = data.qr_uri || data.uri || data.url
    if (!uri) return
    const image = await QRCode.toDataURL(uri,{width:200,margin:3}).catch(() => '')
    if (signedIn() && version === factorVersion) qr.value = image
  } catch (error) {
    if (!signedIn() || version !== factorVersion) return
    ElMessage.error(message(error))
    factorVisible.value = false
    await load()
  } finally {
    if (version === factorVersion) factorLoading.value = false
  }
}

async function submitFactor() {
  if (!factorReady.value || !signedIn() || !factorVisible.value) return
  const version = factorVersion
  const turnOff = disabling.value
  factorLoading.value = true
  try {
    if (turnOff) await disable2FA(code.value)
    else await verify2FA(code.value)
    if (!signedIn()) return
    ElMessage.success(t(turnOff ? 'adminUser.totpDisableSuccess' : 'adminUser.totpSetupSuccess'))
    if (version === factorVersion) factorVisible.value = false
    await load()
  } catch (error) {
    if (!signedIn() || version !== factorVersion) return
    if (['TOTP_STATE_CHANGED','TOTP_ALREADY_ENABLED'].includes(error.code)) {
      factorVisible.value = false
      ElMessage.warning(message(error))
      await load()
    } else {
      factorError.value = message(error)
    }
  } finally {
    if (version === factorVersion) factorLoading.value = false
  }
}
onMounted(load)
onBeforeUnmount(() => {
  active = false
  clearFactor()
  form.value.password = ''
})
</script>

<style scoped>
.personal { margin-bottom:16px; }
.profile,.security,.account-tools,.account-tools > div { display:flex; align-items:center; gap:12px; }
.profile,.account-tools { flex-wrap:wrap; }
.profile-body { flex:1; min-width:140px; display:grid; gap:3px; overflow-wrap:anywhere; }
.identity { display:grid; place-items:center; background:#e8f0fe; color:var(--accent); border-radius:50%; width:40px; height:40px; font-size:21px; }
.security { flex-wrap:wrap; gap:8px; }
.security .el-icon { font-size:17px; }
.security .el-button { margin-left:8px; }
.account-tools { margin-bottom:15px; }
.account-tools > div { flex:1; min-width:160px; }
.account-tools .el-input { width:230px; }
.admin-user-page .dim { font-size:13px; }
.self { margin-left:6px; }
.qr { text-align:center; }
.qr img { display:block; margin:10px auto; }
.account-note { color:var(--muted); margin:0 0 12px; }
.el-form { margin-top:16px; }
.el-alert { margin-bottom:16px; }
code { overflow-wrap:anywhere; font-size:14px; }
@media (max-width:640px) {
  .account-tools > div { flex-basis:100%; }
  .account-tools .el-input { min-width:0; width:auto; flex:1; }
  .security { flex-basis:100%; border-top:1px solid var(--line); padding-top:12px; }
  .security .el-button { margin-left:auto; }
}
</style>
