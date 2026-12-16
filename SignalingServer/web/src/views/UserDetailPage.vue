<template>
  <div class="user-detail-page" v-loading="loading">
    <div class="page-header">
      <el-button :icon="ArrowLeft" @click="router.back()">{{ t('common.back') }}</el-button>
      <h2>{{ t('userMgmt.detail') }}</h2>
      <!-- §2.17: kick the user off every active session and emit
           session.revoked. Useful when an account is suspected of being
           compromised. -->
      <div class="header-actions">
        <el-button size="small" :disabled="loading || revoking" @click="loadDetail()">{{ t('management.refresh') }}</el-button>
        <el-button type="warning" size="small" :loading="revoking" @click="handleRevokeSessions" :disabled="loading || failed || !user.id || (sessionsAvailable && !activeSessions.length)">
          {{ t('userMgmt.revokeSessions') }}
        </el-button>
      </div>
    </div>

    <el-empty v-if="failed" :description="t('management.loadingFailed')">
      <el-button @click="loadDetail()">{{ t('management.retry') }}</el-button>
    </el-empty>
    <template v-else-if="user.id">
    <!-- User Info -->
    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><User /></el-icon>
          <span>{{ t('userMgmt.basicInfo') }}</span>
          <el-tag :type="user.status ? 'success' : 'info'" size="small" style="margin-left: auto">
            {{ user.status ? t('common.enabled') : t('common.disabled') }}
          </el-tag>
        </div>
      </template>
      <el-descriptions :column="compact ? 1 : 2" border size="small" label-width="105px">
        <el-descriptions-item label="ID">{{ user.id }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.username')">{{ user.username }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.phone')">{{ user.phone || '-' }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.email')">{{ user.email || '-' }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.level')">
          <el-tag size="small">{{ user.level }}</el-tag>
        </el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.channelType')">
          <el-tag :type="user.channel_type === '全球' ? 'success' : 'warning'" size="small">
            {{ channelName(user.channel_type) }}
          </el-tag>
        </el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.deviceCount')">{{ user.device_count }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.createdAt')">{{ formatDate(user.created_at) }}</el-descriptions-item>
      </el-descriptions>
    </el-card>

    <!-- Bound Devices -->
    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><Monitor /></el-icon>
          <span>{{ t('userMgmt.boundDevices') }}</span>
        </div>
      </template>
      <section v-if="compact" class="detail-list">
        <el-empty v-if="!devices.length" :description="t('common.noData')" />
        <article v-for="row in devices" :key="row.device_id">
          <div class="summary">
            <strong>{{ row.remark || row.device_name || row.device_id }}</strong>
            <el-tag size="small" :type="row.online ? 'success' : 'info'">{{ t(row.online ? 'devices.online' : 'devices.offline') }}</el-tag>
          </div>
          <div v-if="row.remark && row.device_name && row.remark !== row.device_name">{{ row.device_name }}</div>
          <div>{{ row.device_id }} · {{ row.os }} {{ row.os_version }}</div>
          <div class="secondary">UUID · {{ row.device_uuid || '—' }}</div>
          <div class="secondary">{{ t('devices.lastSeen') }} · {{ formatDate(row.last_seen_at) }}</div>
        </article>
      </section>
      <el-table v-else :empty-text="t('common.noData')" :data="devices" stripe style="width: 100%" size="small">
        <el-table-column prop="device_id" :label="t('devices.deviceId')" width="110" />
        <el-table-column :label="t('management.deviceName')" min-width="150">
          <template #default="{ row }">
            <div>{{ row.remark || row.device_name || '—' }}</div>
            <span class="secondary" v-if="row.remark && row.remark !== row.device_name">{{ row.device_name }}</span>
          </template>
        </el-table-column>
        <el-table-column prop="device_uuid" label="UUID" min-width="180" show-overflow-tooltip />
        <el-table-column :label="t('devices.os')" min-width="120">
          <template #default="{ row }">
            {{ row.os }}{{ row.os_version ? ' ' + row.os_version : '' }}
          </template>
        </el-table-column>
        <el-table-column :label="t('devices.status')" width="90">
          <template #default="{ row }">
            <el-tag :type="row.online ? 'success' : 'info'" size="small">
              {{ row.online ? t('devices.online') : t('devices.offline') }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column :label="t('devices.lastSeen')" width="170">
          <template #default="{ row }">
            {{ formatDate(row.last_seen_at) }}
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <!-- Active sessions (§2.2 admin users/:id/details.sessions).
         Each row represents an active refresh-token family for the user
         — i.e. a logged-in device / browser session. Useful for
         cross-checking unexpected activity before clicking "Kick". -->
    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><Connection /></el-icon>
          <span>{{ t('management.sessions') }}</span>
        </div>
      </template>
      <el-alert v-if="!sessionsAvailable" type="warning" :closable="false" :title="t('management.sessionUnavailable')" />
      <section v-else-if="compact" class="detail-list">
        <el-empty v-if="!activeSessions.length" :description="t('userMgmt.noActiveSessions')" />
        <article v-for="row in activeSessions" :key="row.id">
          <strong>{{ row.user_agent || '—' }}</strong>
          <div>IP · {{ row.ip || '—' }}</div>
          <div class="secondary">{{ t('management.lastActivity') }} · {{ formatDate(row.last_seen) }}</div>
          <div class="secondary">{{ t('management.loginLabel') }} · {{ formatDate(row.created_at) }}</div>
          <div class="secondary">ID · {{ row.id }}</div>
        </article>
      </section>
      <el-table v-else :empty-text="t('userMgmt.noActiveSessions')" :data="activeSessions" stripe style="width: 100%" size="small">
        <el-table-column prop="id" :label="t('userMgmt.sessionId')" min-width="180" show-overflow-tooltip />
        <el-table-column prop="user_agent" :label="t('userMgmt.userAgent')" min-width="220" show-overflow-tooltip />
        <el-table-column prop="ip" label="IP" width="140" />
        <el-table-column :label="t('userMgmt.lastSeen')" width="170">
          <template #default="{ row }">
            {{ formatDate(row.last_seen) }}
          </template>
        </el-table-column>
        <el-table-column :label="t('userMgmt.loggedInAt')" width="170">
          <template #default="{ row }">
            {{ formatDate(row.created_at) }}
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <!-- Connection History -->
    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><Connection /></el-icon>
          <span>{{ t('userMgmt.connectionHistory') }}</span>
          <small>{{ t('management.historyHint') }}</small>
        </div>
      </template>
      <section v-if="compact" class="detail-list">
        <el-empty v-if="!connectionHistory.length" :description="t('dashboard.noActivity')" />
        <article v-for="(row, index) in connectionHistory" :key="row.id || index">
          <div class="summary">
            <strong>{{ row.device_name || row.device_id }}</strong>
            <el-tag :type="row.status === 'success' ? 'success' : 'warning'" size="small">{{ historyStatus(row) }}</el-tag>
          </div>
          <div>{{ row.device_id }} · {{ formatDate(row.created_at) }}</div>
          <div v-if="row.error_msg" class="secondary">{{ row.error_msg }}</div>
        </article>
      </section>
      <el-table v-else :empty-text="t('dashboard.noActivity')" :data="connectionHistory" stripe style="width: 100%" size="small">
        <el-table-column prop="created_at" :label="t('dashboard.time')" width="180">
          <template #default="{ row }">{{ formatDate(row.created_at) }}</template>
        </el-table-column>
        <el-table-column prop="device_id" :label="t('dashboard.deviceId')" width="120" />
        <el-table-column prop="device_name" :label="t('management.deviceName')" width="150" />
        <el-table-column prop="error_msg" :label="t('dashboard.details')" show-overflow-tooltip />
        <el-table-column prop="status" :label="t('common.status')" width="100">
          <template #default="{ row }">
            <el-tag :type="row.status === 'success' ? 'success' : 'warning'" size="small">
              {{ historyStatus(row) }}
            </el-tag>
          </template>
        </el-table-column>
      </el-table>
    </el-card>
    </template>
  </div>
</template>

<script setup>
import { ref, watch, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter, useRoute } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { ArrowLeft, User, Monitor, Connection } from '@element-plus/icons-vue'
import { getUserDetail, revokeUserSessions, normalizeUser } from '../api/users.js'

const { t, locale } = useI18n()
const router = useRouter()
const viewport = window.matchMedia('(max-width: 1169px)')
const compact = ref(viewport.matches)
function resizePage() { compact.value = viewport.matches }
viewport.addEventListener('change', resizePage)
onBeforeUnmount(() => viewport.removeEventListener('change', resizePage))

const route = useRoute()
const loading = ref(false)
const sessionsAvailable = ref(false)
const revoking = ref(false)
const failed = ref(false)
let request = 0

const user = ref({})
const devices = ref([])
const activeSessions = ref([])
const connectionHistory = ref([])

function historyStatus(row) {
  return t(row.status === 'success' ? 'common.success' : row.status === 'timeout' ? 'management.timeout' : 'common.failed')
}

function channelName(value) {
  if (value === '全球') return t('userMgmt.channelGlobal')
  if (value === '中国大陆') return t('userMgmt.channelChina')
  return value || t('management.channelUnknown')
}

function formatDate(dateStr) {
  if (!dateStr) return '-'
  return new Date(dateStr).toLocaleString(locale.value)
}

async function loadDetail() {
  const seq = ++request
  const id = route.params.id
  if (!id) return
  if (String(user.value.id) !== id) user.value = {}

  loading.value = true
  try {
    // §2.2: /v1/admin/users/:id/details returns
    //   {user, devices, sessions:[{id,user_agent,ip,last_seen,created_at}],
    //    connection_history}
    // (admin_users_handler.go GetDetails — sessions field was added in
    //  the stage-1 3rd-pass architect review, §6 "/v1/admin/users/:id/
    //  details includes active sessions list").
    const data = await getUserDetail(id)
    if (seq !== request) return
    sessionsAvailable.value = data.sessions_available !== false
    failed.value = false
    user.value              = normalizeUser(data.user || data)
    devices.value           = data.devices || data.items || []
    activeSessions.value    = Array.isArray(data.sessions) ? data.sessions : []
    connectionHistory.value = data.connection_history || data.connectionHistory || []
  } catch {
    if (seq === request) failed.value = true
  } finally {
    if (seq === request) loading.value = false
  }
}

async function handleRevokeSessions() {
  const { id, username } = user.value
  if (!id || revoking.value) return
  revoking.value = true
  try {
    await ElMessageBox.confirm(t('management.endSessions', { name: username }), t('common.confirm'), { type: 'warning' })
    if (String(id) !== route.params.id) return
    await revokeUserSessions(id)
    ElMessage.success(t('common.success'))
    if (String(id) === route.params.id) await loadDetail()
  } catch (e) {
    if (e !== 'cancel' && e !== 'close') ElMessage.error(e.message || t('management.saveFailed'))
  } finally {
    revoking.value = false
  }
}

watch(() => route.params.id, loadDetail, { immediate: true })
</script>

<style scoped>
.user-detail-page {
  width: 100%;
  padding: 20px;
  box-sizing: border-box;
}

.page-header {
  display: flex;
  align-items: center;
  gap: 16px;
  margin-bottom: 20px;
}

.page-header h2 {
  margin: 0;
  font-size: 22px;
  font-weight: 600;
  color: #303133;
}

.header-actions {
  margin-left: auto;
  display: flex;
  gap: 8px;
}

.info-card {
  margin-bottom: 16px;
  border-radius: 8px;
}

.card-header {
  display: flex;
  align-items: center;
  gap: 8px;
  font-weight: 600;
}
.detail-list article { overflow-wrap:anywhere; font-size:13px; line-height:1.7 }
.detail-list article + article { margin-top:12px; padding-top:12px; border-top:1px solid var(--line) }
.summary { display:flex; align-items:center; justify-content:space-between; gap:12px }
.summary strong { color:var(--ink); font-size:14px }
.summary .el-tag { flex-shrink:0 }
.secondary, .card-header small { color:var(--muted); font-size:12px; font-weight:400 }
@media (max-width:520px) {
  .user-detail-page :deep(.el-descriptions__label) { width:96px !important; }
  .user-detail-page :deep(.el-descriptions__cell) { font-size:13px; line-height:1.6 }
}
</style>
