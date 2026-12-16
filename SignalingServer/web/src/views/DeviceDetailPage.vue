<template>
  <div class="device-detail-page" v-loading="loading">
    <div class="page-header">
      <el-button :icon="ArrowLeft" @click="back">{{ t('common.back') }}</el-button>
      <h2>{{ device.device_name || t('devices.detail') }}</h2>
      <!-- Admin actions (§2.2 / §2.17):
             • forceUnbind keeps the row, clears user_id + logged_in_intent
             • rotateSecret invalidates current device_secret (host re-provisions)
             • delete removes the row entirely -->
      <div class="header-actions">
        <el-button type="warning" size="small" @click="handleForceUnbind" :disabled="!device.user_id || !device.device_id || loading || acting">
          {{ t('devices.forceUnbind') }}
        </el-button>
        <el-button type="danger" size="small" @click="handleRotateSecret" :disabled="!device.device_id || loading || acting">
          {{ t('devices.rotateSecret') }}
        </el-button>
        <el-button type="danger" size="small" plain @click="handleDelete" :disabled="!device.device_id || loading || acting">
          {{ t('common.delete') }}
        </el-button>
      </div>
    </div>

    <el-result v-if="failed" icon="warning" :title="t('ops.readError')">
      <template #extra><el-button @click="loadDetail">{{ t('ops.retry') }}</el-button></template>
    </el-result>
    <template v-if="device.device_id">
    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><Monitor /></el-icon>
          <span>{{ t('devices.basicInfo') }}</span>
          <el-tag :type="isOnline(device) ? 'success' : 'info'" size="small" style="margin-left: auto">
            {{ isOnline(device) ? t('devices.online') : t('devices.offline') }}
          </el-tag>
        </div>
      </template>
      <el-descriptions :column="compact ? 1 : 2" border size="small">
        <el-descriptions-item :label="t('devices.deviceId')">{{ device.device_id }}</el-descriptions-item>
        <el-descriptions-item label="UUID">{{ device.device_uuid }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.os')">{{ device.os }}{{ device.os_version ? ' ' + device.os_version : '' }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.appVersion')">{{ device.app_version || '-' }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.lastSeen')">{{ formatDate(device.last_seen_at || device.last_seen) }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.createdAt')">{{ formatDate(device.created_at) }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.heartbeat')">
          <el-tag :type="device.presence?.heartbeat ? 'success' : 'info'" size="small">
            {{ device.presence?.heartbeat ? t('common.on') : t('common.off') }}
          </el-tag>
        </el-descriptions-item>
        <el-descriptions-item :label="t('devices.wsCount')">{{ device.presence?.ws_count ?? 0 }}</el-descriptions-item>
        <el-descriptions-item :label="t('devices.loggedInIntent')">
          <el-tag :type="device.logged_in_intent ? 'success' : 'info'" size="small">
            {{ device.logged_in_intent ? t('common.on') : t('common.off') }}
          </el-tag>
        </el-descriptions-item>
        <el-descriptions-item :label="t('devices.offlineReason')" :span="2">
          {{ isOnline(device) ? '—' : t(reasonKey(device.offline_reason)) }}
        </el-descriptions-item>
      </el-descriptions>
    </el-card>

    <el-card shadow="never" class="info-card" v-if="boundUser">
      <template #header>
        <div class="card-header">
          <el-icon><User /></el-icon>
          <span>{{ t('devices.boundUser') }}</span>
        </div>
      </template>
      <el-descriptions :column="compact ? 1 : 2" border size="small">
        <el-descriptions-item :label="t('userMgmt.username')">{{ boundUser.username }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.phone')">{{ boundUser.phone || '-' }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.email')">{{ boundUser.email || '-' }}</el-descriptions-item>
        <el-descriptions-item :label="t('userMgmt.level')">
          <el-tag size="small">{{ boundUser.level }}</el-tag>
        </el-descriptions-item>
      </el-descriptions>
    </el-card>

    <el-card shadow="never" class="info-card">
      <template #header>
        <div class="card-header">
          <el-icon><Connection /></el-icon>
          <span>{{ t('devices.connectionHistory') }}</span>
        </div>
      </template>
      <el-table :data="connectionHistory" stripe style="width: 100%" size="small">
        <el-table-column prop="created_at" :label="t('dashboard.time')" width="180">
          <template #default="{row}">{{ formatDate(row.created_at) }}</template>
        </el-table-column>
        <el-table-column prop="device_name" :label="t('dashboard.activity')" width="150" />
        <el-table-column prop="error_msg" :label="t('dashboard.details')" show-overflow-tooltip />
        <el-table-column prop="status" :label="t('common.status')" width="100">
          <template #default="{ row }">
            <el-tag :type="row.status === 'success' ? 'success' : 'warning'" size="small">
              {{ row.status === 'success' ? t('common.success') : row.status === 'timeout' ? t('ops.timeout') : t('common.failed') }}
            </el-tag>
          </template>
        </el-table-column>
      </el-table>

    </el-card>
    </template>
  </div>
</template>

<script setup>
import { ref, onMounted, onUnmounted } from 'vue'
import { reasonKey } from '../utils/deviceStatus.js'
import { useI18n } from 'vue-i18n'
import { useRouter, useRoute } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { ArrowLeft, Monitor, User, Connection } from '@element-plus/icons-vue'
import {
  getDeviceDetail,
  deleteDevice,
  forceUnbindDevice,
  rotateDeviceSecret,
} from '../api/admin_device.js'

const { t, locale } = useI18n()
const router = useRouter()
const route = useRoute()
const loading = ref(false)

const media=window.matchMedia('(max-width: 720px)')
const compact=ref(media.matches)
const syncWidth=()=>{ compact.value=media.matches }
media.addEventListener('change',syncWidth)
onUnmounted(()=>media.removeEventListener('change',syncWidth))
const failed = ref(false)
const acting = ref(false)
function back() {
  if (history.state?.back?.split('?')[0] === '/devices') router.back()
  else router.replace('/devices')
}
const device = ref({})
const boundUser = ref(null)
const connectionHistory = ref([])

function formatDate(dateStr) {
  if (!dateStr) return '-'
  return new Date(dateStr).toLocaleString(locale.value)
}

function isOnline(value) {
  return Boolean(value.online)
}

async function loadDetail() {
  const deviceId = route.params.deviceId
  if (!deviceId) return
  failed.value = false
  loading.value = true
  try {
    // §2.2: GET /v1/admin/devices/:id returns a flat device object
    // (admin_devices_handler.go::deviceAdminJSON) with an embedded
    // `user` key when the device is bound, plus recent
    // `connection_history` rows for this device.
    const data = await getDeviceDetail(deviceId)
    device.value = data.device || data
    boundUser.value = data.user || data.boundUser || data.bound_user || null
    connectionHistory.value = data.connectionHistory || data.connection_history || []
  } catch (e) {
    failed.value = true
    device.value = {}
    ElMessage.error(t('devices.loadFailed') + ': ' + e.message)
  } finally {
    loading.value = false
  }
}

async function handleForceUnbind() {
  try {
    await ElMessageBox.confirm(
      t('devices.forceUnbindConfirm'),
      device.value.device_id,
      { type: 'warning' },
    )
  } catch { return }
  if (acting.value) return
  acting.value=true
  try {
    await forceUnbindDevice(device.value.device_id)
    ElMessage.success(t('common.success'))
    loadDetail()
  } catch (e) {
    ElMessage.error(e.message)
  } finally { acting.value=false }
}

async function handleRotateSecret() {
  try {
    await ElMessageBox.confirm(
      t('devices.rotateSecretConfirm'),
      device.value.device_id,
      { type: 'warning' },
    )
  } catch { return }
  if (acting.value) return
  acting.value=true
  try {
    // §2.17: server returns {device_id, device_secret} (plaintext, once).
    // We intentionally don't surface the plaintext in UI — the host is
    // expected to re-provision on the next 401 and never needs a human
    // to copy the secret around. We show a success toast acknowledging
    // the rotation and leave further recovery to the host's auto flow.
    await rotateDeviceSecret(device.value.device_id)
    ElMessage.success(t('devices.rotateSecretSuccess'))
  } catch (e) {
    ElMessage.error(e.message)
  } finally { acting.value=false }
}

async function handleDelete() {
  try {
    await ElMessageBox.confirm(
      t('devices.deleteConfirm'),
      device.value.device_id,
      { type: 'warning' },
    )
  } catch { return }
  if (acting.value) return
  acting.value=true
  try {
    await deleteDevice(device.value.device_id)
    ElMessage.success(t('common.success'))
    back()
  } catch (e) {
    ElMessage.error(e.message)
  } finally { acting.value=false }
}

onMounted(loadDetail)
</script>

<style scoped>
.device-detail-page {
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
</style>
