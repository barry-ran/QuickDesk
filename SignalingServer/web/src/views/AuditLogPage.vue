<template>
  <div class="audit-page" v-loading="loading">
    <div class="page-header">
      <h2>{{ t('auditLog.title') }}</h2>
      <div class="header-actions">
        <el-dropdown v-if="canExport" :disabled="loading || exporting || failed || pendingSearch || !logs.length" @command="exportLogs">
          <el-button :icon="Download" size="small" :loading="exporting" :disabled="loading || failed || pendingSearch || !logs.length" :title="pendingSearch ? t('management.auditFiltersHint') : ''">
            {{ t('management.exportMatching') }}<el-icon class="el-icon--right"><ArrowDown /></el-icon>
          </el-button>
          <template #dropdown>
            <el-dropdown-menu>
              <el-dropdown-item command="csv">{{ t('auditLog.exportCsv') }}</el-dropdown-item>
              <el-dropdown-item command="json">{{ t('auditLog.exportJson') }}</el-dropdown-item>
            </el-dropdown-menu>
          </template>
        </el-dropdown>
        <el-button type="primary" :icon="Refresh" size="small" @click="handleFilter">{{ t('common.refresh') }}</el-button>
      </div>
    </div>

    <el-card shadow="never" class="filter-card">
      <div class="filter-bar">
        <el-select v-model="filters.action" :placeholder="t('auditLog.filterAction')" filterable clearable allow-create style="width: 210px" @change="handleFilter">
          <el-option v-for="event in auditActions" :key="event" :label="eventLabel(event)" :value="event" />
        </el-select>
        <el-input
          v-model="filters.admin"
          :placeholder="t('management.actorHint')"
          clearable
          style="width: 190px"
          @clear="handleFilter"
          @keyup.enter="handleFilter"
        />
        <div v-if="compact || (dateRange && (!dateRange[0] || !dateRange[1]))" class="compact-range">
          <el-date-picker type="date" :model-value="dateRange?.[0]" :placeholder="t('auditLog.startDate')"
            :disabled-date="date => !!dateRange?.[1] && date > dateRange[1]" @update:model-value="value => updateDate(0, value)" />
          <el-date-picker type="date" :model-value="dateRange?.[1]" :placeholder="t('auditLog.endDate')"
            :disabled-date="date => !!dateRange?.[0] && date < dateRange[0]" @update:model-value="value => updateDate(1, value)" />
        </div>
        <el-date-picker
          v-else
          v-model="dateRange"
          type="daterange"
          :start-placeholder="t('auditLog.startDate')"
          :end-placeholder="t('auditLog.endDate')"
          size="default"
          style="width: 280px"
          @change="handleFilter"
        />
        <el-button type="primary" :icon="Search" @click="handleFilter">{{ t('common.search') }}</el-button>
        <el-button @click="resetFilters">{{ t('common.reset') }}</el-button>
      </div>
    </el-card>

    <el-card shadow="never" style="margin-top: 16px">
      <el-empty v-if="failed" :description="t('management.loadingFailed')">
        <el-button @click="handleFilter">{{ t('management.retry') }}</el-button>
      </el-empty>
      <section v-else-if="compact" class="audit-list">
        <el-empty v-if="!logs.length" :description="t('management.noMatching')" />
        <article v-for="row in logs" :key="row.id">
          <div class="entry-header">
            <strong>{{ eventLabel(row.action) }}</strong>
            <time>{{ formatDate(row.created_at) }}</time>
          </div>
          <div>{{ actorName(row) }} · {{ row.ip || '—' }}</div>
          <div v-if="row.resource_type">{{ t('management.resources') }} · {{ resourceName(row.resource_type) }} {{ row.resource_id }}</div>
          <div v-if="row.details" class="entry-detail">{{ row.details }}</div>
        </article>
      </section>
      <el-table v-else :data="logs" stripe style="width: 100%" size="small" :empty-text="t('management.noMatching')">
        <el-table-column prop="created_at" :label="t('auditLog.time')" width="170">
          <template #default="{ row }">{{ formatDate(row.created_at) }}</template>
        </el-table-column>
        <el-table-column prop="admin_username" :label="t('auditLog.admin')" min-width="132" show-overflow-tooltip>
          <template #default="{ row }">{{ actorName(row) }}</template>
        </el-table-column>
        <el-table-column prop="action" :label="t('auditLog.action')" min-width="185" show-overflow-tooltip>
          <template #default="{ row }">
            <el-tag size="small" :title="row.action">{{ eventLabel(row.action) }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column :label="t('management.resources')" width="155" show-overflow-tooltip>
          <template #default="{ row }">{{ resourceName(row.resource_type) }} {{ row.resource_id }}</template>
        </el-table-column>
        <el-table-column prop="details" :label="t('auditLog.details')" min-width="195" show-overflow-tooltip />
        <el-table-column prop="ip" label="IP" width="140" />
      </el-table>

      <div v-if="!failed" class="pagination-bar">
        <!-- §3.1 cursor-based pagination. See components/CursorPagination.vue. -->
        <CursorPagination
          :cursor-stack="pagination.cursorStack"
          :next-cursor="pagination.nextCursor"
          :total="pagination.total"
          :limit="pagination.limit"
          :loading="loading"
          @prev="goPrevPage"
          @next="goNextPage"
          @update:limit="onLimitChange"
        />
      </div>
    </el-card>
  </div>
</template>

<script setup>
import { ref, reactive, computed, onMounted, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage } from 'element-plus'
import { ArrowDown, Download, Refresh, Search } from '@element-plus/icons-vue'
import { getAdminInfo } from '../api/auth.js'
import { auditActions, auditDates, exportAuditLogs, getAuditLogs } from '../api/audit.js'
import CursorPagination from '../components/CursorPagination.vue'

const { t, locale } = useI18n()
const loading = ref(false)
const viewport = window.matchMedia('(max-width: 1250px)')
const compact = ref(viewport.matches)
function resizePage() { compact.value = viewport.matches }
viewport.addEventListener('change', resizePage)
onBeforeUnmount(() => viewport.removeEventListener('change', resizePage))

const exporting = ref(false)
const logs = ref([])
const dateRange = ref(null)
const failed = ref(false)
const canExport = getAdminInfo()?.role === 'super_admin'
const filters = reactive({ action: '', admin: '' })
const pagination = reactive({ cursorStack: [''], nextCursor: '', total: 0, limit: 20 })
const applied = ref({ action: '', admin: '' })
const pendingSearch = computed(() => filters.admin.trim() !== applied.value.admin)
let request = 0

function actorName(row) {
  return row.admin_username || (row.admin_id ? '#' + row.admin_id : '—')
}

function updateDate(index, value) {
  const next = [...(dateRange.value || [null, null])]
  next[index] = value
  dateRange.value = next[0] || next[1] ? next : null
  handleFilter()
}

function formatDate(value) {
  return value ? new Date(value).toLocaleString(locale.value) : '—'
}

const targetKeys = {
  user: 'targetUser', admin_user: 'targetAdmin', device: 'targetDevice', group: 'targetGroup',
  settings: 'targetSettings', preset: 'targetPreset', session_recording: 'targetRecording', audit_log: 'targetAudit',
}

function resourceName(type) {
  return Object.hasOwn(targetKeys, type) ? t('management.' + targetKeys[type]) : type
}

function eventLabel(action) {
  return auditActions.includes(action) ? t('management.event_' + action.replaceAll('.', '_')) : action
}

function currentFilters() {
  return { action: filters.action || '', admin: filters.admin.trim(), ...auditDates(dateRange.value) }
}

async function loadLogs(stack = pagination.cursorStack, query = applied.value, limit = pagination.limit) {
  const seq = ++request
  loading.value = true
  try {
    const data = await getAuditLogs({ ...query, cursor: stack.at(-1), limit })
    if (seq !== request) return
    applied.value = query
    logs.value = data.items ?? []
    Object.assign(pagination, { cursorStack: stack, nextCursor: data.next_cursor || '', limit, total: data.total ?? 0 })
    failed.value = false
  } catch (e) {
    if (seq !== request) return
    failed.value = true
    ElMessage.error(e.code === 'AUDIT_RANGE_INVALID' ? t('management.auditRange') : t('management.loadingFailed'))
  } finally {
    if (seq === request) loading.value = false
  }
}

function goPrevPage() {
  if (!loading.value && pagination.cursorStack.length > 1) loadLogs(pagination.cursorStack.slice(0, -1))
}

function goNextPage() {
  if (!loading.value && pagination.nextCursor) loadLogs([...pagination.cursorStack, pagination.nextCursor])
}

function onLimitChange(n) {
  loadLogs([''], currentFilters(), n)
}

function handleFilter() {
  loadLogs([''], currentFilters())
}

function resetFilters() {
  filters.action = ''
  filters.admin = ''
  dateRange.value = null
  handleFilter()
}

async function exportLogs(format) {
  if (!canExport || loading.value || failed.value || exporting.value || pendingSearch.value) return
  exporting.value = true
  try {
    const { blob, filename } = await exportAuditLogs(format, applied.value)
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = filename || `audit-logs.${format}`
    link.click()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  } catch (error) {
    const label = error.code === 'AUDIT_EXPORT_TOO_LARGE' ? 'management.auditTooLarge'
      : error.status === 403 ? 'management.auditSuper' : 'auditLog.exportFailed'
    ElMessage.error(t(label))
  } finally {
    exporting.value = false
  }
}

onMounted(handleFilter)
</script>

<style scoped>
.audit-page { width: 100%; padding: 20px; box-sizing: border-box; }
.page-header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 16px; }
.page-header h2 { margin: 0; font-size: 24px; font-weight: 600; color: #303133; }
.header-actions { display: flex; gap: 8px; }
.filter-card { border-radius: 8px; }
.filter-bar { display: flex; gap: 12px; flex-wrap: wrap; align-items: center; }
.pagination-bar { display: flex; justify-content: flex-end; margin-top: 16px; }
.compact-range { display:grid; grid-template-columns:repeat(2, minmax(0, 1fr)); gap:8px; width:min(100%,340px) }
.compact-range :deep(.el-date-editor) { width:100%; min-width:0 }
.audit-list article { font-size:13px; line-height:1.7; overflow-wrap:anywhere }
.audit-list article + article { border-top:1px solid var(--line); margin-top:12px; padding-top:12px }
.entry-header { display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:4px 12px }
.entry-header strong { color:var(--ink); font-size:14px }
.entry-header time, .entry-detail { color:var(--muted); font-size:12px }
</style>
