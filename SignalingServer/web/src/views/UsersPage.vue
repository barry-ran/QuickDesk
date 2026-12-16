<template>
  <div class="users-page" v-loading="loading || mutation">
    <div class="page-header">
      <h2>{{ t('userMgmt.title') }}</h2>
      <div class="header-actions">
        <el-button :icon="Download" size="small" @click="handleExport" :disabled="!users.length || failed">{{ t('management.exportPage') }}</el-button>
        <el-button type="primary" :icon="Plus" size="small" @click="handleAdd">{{ t('userMgmt.addUser') }}</el-button>
      </div>
    </div>

    <!-- Filters -->
    <el-card shadow="never" class="filter-card">
      <div class="filter-bar">
        <el-input
          v-model="filters.search"
          :placeholder="t('userMgmt.searchPlaceholder')"
          clearable
          style="width: 240px"
          @clear="resetCursorAndReload"
          @keyup.enter="resetCursorAndReload"
        >
          <template #prefix><el-icon><Search /></el-icon></template>
        </el-input>
        <div class="account-filters">
        <el-select v-model="filters.level" :placeholder="t(compact ? 'management.tier' : 'userMgmt.filterLevel')" clearable style="width: 120px" @change="resetCursorAndReload">
          <el-option label="V1" value="V1" />
          <el-option label="V2" value="V2" />
          <el-option label="V3" value="V3" />
          <el-option label="V4" value="V4" />
          <el-option label="V5" value="V5" />
        </el-select>
        <el-select v-model="filters.status" :placeholder="t(compact ? 'common.status' : 'userMgmt.filterStatus')" clearable style="width: 120px" @change="resetCursorAndReload">
          <el-option :label="t('common.enabled')" value="true" />
          <el-option :label="t('common.disabled')" value="false" />
        </el-select>
        <el-select v-model="filters.channel_type" :placeholder="t(compact ? 'management.channel' : 'userMgmt.filterChannel')" clearable style="width: 140px" @change="resetCursorAndReload">
          <el-option :label="t('userMgmt.channelGlobal')" value="全球" />
          <el-option :label="t('userMgmt.channelChina')" value="中国大陆" />
        </el-select>
        </div>
        <el-button type="primary" :icon="Search" @click="resetCursorAndReload">{{ t('common.search') }}</el-button>
        <el-button @click="resetFilters">{{ t('common.reset') }}</el-button>
      </div>
    </el-card>

    <!-- Batch Toolbar -->
    <div v-if="selectedIds.length > 0" class="batch-bar">
      <span>{{ t('batch.selected', { count: selectedIds.length }) }}</span>
      <el-button size="small" @click="handleBatch('enable')">{{ t('batch.enable') }}</el-button>
      <el-button size="small" @click="handleBatch('disable')">{{ t('batch.disable') }}</el-button>
      <el-button size="small" type="danger" @click="handleBatch('delete')">{{ t('batch.delete') }}</el-button>
      <el-button size="small" @click="handleBatch('set_level')">{{ t('batch.setLevel') }}</el-button>
    </div>

    <!-- Table -->
    <el-card shadow="never" style="margin-top: 16px">
      <el-empty v-if="failed" :description="t('management.loadingFailed')">
        <el-button @click="resetCursorAndReload">{{ t('management.retry') }}</el-button>
      </el-empty>
      <template v-else-if="compact">
        <div class="small-toolbar">
          <el-checkbox :disabled="!users.length" :model-value="!!users.length && selectedIds.length === users.length"
            :indeterminate="selectedIds.length > 0 && selectedIds.length < users.length"
            @change="all => selectedIds = all ? users.map(row => row.id) : []">{{ t('management.pageSelection') }}</el-checkbox>
          <el-select v-model="sort.field" :aria-label="t('management.sortBy')" @change="resetCursorAndReload">
            <el-option value="created_at" :label="t('management.created')" />
            <el-option value="id" label="ID" />
            <el-option value="username" :label="t('userMgmt.username')" />
            <el-option value="level" :label="t('management.tier')" />
            <el-option value="device_count" :label="t('management.devices')" />
          </el-select>
          <el-button :icon="sort.order === 'asc' ? SortUp : SortDown"
            :aria-label="t('management.' + (sort.order === 'asc' ? 'desc' : 'asc'))"
            @click="toggleOrder" />
        </div>
        <el-empty v-if="!users.length" :description="t('management.noMatching')" />
        <article v-for="row in users" :key="row.id" class="small-account">
          <div class="identity-line">
            <el-checkbox :model-value="selectedIds.includes(row.id)" :aria-label="row.username"
              @change="active => selectOne(row.id, active)" />
            <router-link :to="'/users/' + row.id">{{ row.username }}</router-link>
            <el-tag size="small" :type="getLevelType(row.level)">{{ row.level }}</el-tag>
            <el-switch :model-value="row.status" :disabled="mutation || loading"
              :aria-label="row.username + ' ' + t('common.status')" @change="v => handleStatusChange(row, v)" />
          </div>
          <div class="account-meta">#{{ row.id }} · {{ channelName(row.channel_type) }} · {{ t('management.countLabel', {count:row.device_count}) }}</div>
          <div v-if="row.phone">{{ row.phone }}</div>
          <div v-if="row.email">{{ row.email }}</div>
          <div class="row-actions">
            <time>{{ formatDate(row.created_at) }}</time>
            <el-button link type="primary" @click="handleEdit(row)">{{ t('common.edit') }}</el-button>
            <el-button link type="danger" @click="handleDelete(row)">{{ t('common.delete') }}</el-button>
          </div>
        </article>
      </template>
      <el-table
        v-else
        :data="users"
        :empty-text="t('management.noMatching')"
        stripe
        style="width: 100%"
        size="small"
        @sort-change="handleSortChange"
        @row-click="handleRowClick"
        @selection-change="handleSelectionChange"
        row-class-name="clickable-row"
        :default-sort="{prop:sort.field, order:sort.order === 'asc' ? 'ascending' : 'descending'}"
      >
        <el-table-column type="selection" width="40" />
        <el-table-column prop="id" label="ID" width="60" sortable="custom" />
        <el-table-column prop="username" :label="t('userMgmt.username')" min-width="132" sortable="custom" show-overflow-tooltip />
        <el-table-column :label="t('management.contacts')" min-width="176">
          <template #default="{row}">
            <div class="contact" :title="row.phone">{{ row.phone || '—' }}</div>
            <div class="contact secondary" :title="row.email">{{ row.email || '—' }}</div>
          </template>
        </el-table-column>
        <el-table-column prop="level" :label="t('management.tier')" width="77" sortable="custom">
          <template #default="{ row }">
            <el-tag :type="getLevelType(row.level)" size="small">{{ row.level }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="device_count" :label="t('management.devices')" width="90" sortable="custom" />
        <el-table-column prop="channel_type" :label="t('management.channel')" width="91">
          <template #default="{ row }">
            <el-tag :type="row.channel_type === '全球' ? 'success' : 'warning'" size="small">
              {{ channelName(row.channel_type) }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="status" :label="t('common.status')" width="66">
          <template #default="{ row }">
            <el-switch
              :model-value="row.status"
              :disabled="mutation || loading"
              size="small"
              @click.stop
              @change="(val) => handleStatusChange(row, val)"
            />
          </template>
        </el-table-column>
        <el-table-column :label="t('management.created')" width="147" sortable="custom" prop="created_at">
          <template #default="{ row }">
            {{ formatDate(row.created_at) }}
          </template>
        </el-table-column>
        <el-table-column :label="t('common.operation')" width="132" fixed="right">
          <template #default="{ row }">
            <el-button link type="primary" size="small" @click.stop="handleEdit(row)">
              <el-icon><Edit /></el-icon>
              {{ t('common.edit') }}
            </el-button>
            <el-button link type="danger" size="small" @click.stop="handleDelete(row)">
              <el-icon><Delete /></el-icon>
              {{ t('common.delete') }}
            </el-button>
          </template>
        </el-table-column>
      </el-table>

      <div v-if="!failed" class="pagination-bar">
        <!-- §3.1 cursor-based pagination. The Element-Plus el-pagination
             jumper/pager model doesn't fit opaque cursors, so we use the
             custom CursorPagination component that emits prev / next /
             limit change events against the server's {items, next_cursor,
             total} envelope. -->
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

    <!-- Add/Edit Dialog -->
    <el-dialog
      v-model="dialogVisible"
      :title="isEdit ? t('userMgmt.editUser') : t('userMgmt.addUser')"
      class="account-editor"
      width="min(500px, 94vw)"
      top="4vh"
      :close-on-click-modal="false"
      :show-close="!submitting"
      :close-on-press-escape="!submitting"
      @closed="form.password = ''"
      destroy-on-close
    >
      <el-form
        ref="formRef"
        :model="form"
        :rules="rules"
        :disabled="submitting"
        :label-position="compact ? 'top' : 'right'"
        :label-width="compact ? undefined : '108px'"
      >
        <el-form-item :label="t('userMgmt.username')" prop="username">
          <el-input v-model="form.username" :placeholder="t('userMgmt.usernamePlaceholder')" :disabled="isEdit" />
        </el-form-item>
        <el-form-item :label="t('userMgmt.phone')" prop="phone">
          <el-input v-model="form.phone" :placeholder="t('userMgmt.phonePlaceholder')" />
        </el-form-item>
        <el-form-item :label="t('userMgmt.email')" prop="email">
          <el-input v-model="form.email" :placeholder="t('userMgmt.emailPlaceholder')" />
        </el-form-item>
        <el-form-item :label="t('userMgmt.password')" prop="password" v-if="!isEdit">
          <el-input v-model="form.password" type="password" autocomplete="new-password" :placeholder="t('userMgmt.passwordPlaceholder')" show-password />
        </el-form-item>
        <el-form-item :label="t('userMgmt.password')" prop="password" v-else>
          <el-input v-model="form.password" type="password" autocomplete="new-password" :placeholder="t('userMgmt.passwordHint')" show-password />
        </el-form-item>
        <el-form-item :label="t('userMgmt.level')" prop="level">
          <el-select v-model="form.level" :placeholder="t('userMgmt.levelPlaceholder')" style="width: 100%">
            <el-option label="V1" value="V1" />
            <el-option label="V2" value="V2" />
            <el-option label="V3" value="V3" />
            <el-option label="V4" value="V4" />
            <el-option label="V5" value="V5" />
          </el-select>
        </el-form-item>
        <el-form-item :label="t('userMgmt.deviceCount')" prop="device_count">
          <el-input-number v-model="form.device_count" :min="0" :precision="0" style="width: 100%" />
        </el-form-item>
        <el-form-item :label="t('userMgmt.channelType')" prop="channel_type">
          <el-select v-model="form.channel_type" :placeholder="t('userMgmt.channelPlaceholder')" style="width: 100%">
            <el-option :label="t('userMgmt.channelGlobal')" value="全球" />
            <el-option :label="t('userMgmt.channelChina')" value="中国大陆" />
          </el-select>
        </el-form-item>
        <el-form-item :label="t('common.status')" prop="status">
          <el-switch v-model="form.status" :active-text="t('common.enabled')" :inactive-text="t('common.disabled')" />
        </el-form-item>
        <el-alert v-if="!form.status || (isEdit && form.password)" type="warning" :closable="false"
          :title="t(!form.status ? 'management.statusHint' : 'management.passwordKick')" />
      </el-form>
      <template #footer>
        <el-button :disabled="submitting" @click="dialogVisible = false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" @click="handleSubmit" :loading="submitting">
          {{ t('common.confirm') }}
        </el-button>
      </template>
    </el-dialog>

    <!-- Batch Set Level Dialog -->
    <el-dialog v-model="levelDialogVisible" :title="t('batch.setLevel')" width="min(400px,94vw)" :show-close="!mutation" :close-on-click-modal="false" :close-on-press-escape="!mutation" destroy-on-close>
      <p>{{ t('batch.selected', { count: levelTargets.length }) }}</p>
      <el-form>
        <el-form-item :label="t('userMgmt.level')">
          <el-select v-model="selectedLevel" style="width:100%" :placeholder="t('userMgmt.levelPlaceholder')">
            <el-option label="V1" value="V1" />
            <el-option label="V2" value="V2" />
            <el-option label="V3" value="V3" />
            <el-option label="V4" value="V4" />
            <el-option label="V5" value="V5" />
          </el-select>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="levelDialogVisible = false" :disabled="mutation">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" @click="confirmBatchLevel" :loading="mutation" :disabled="!selectedLevel">{{ t('common.confirm') }}</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { ref, reactive, computed, onMounted, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Plus, Edit, Delete, Search, Download, SortUp, SortDown } from '@element-plus/icons-vue'
import { getUsers, createUser, updateUser, deleteUser, batchUsers, userPayload } from '../api/users.js'
import { exportCSV } from '../utils/export.js'
import CursorPagination from '../components/CursorPagination.vue'

const { t, locale } = useI18n()
const router = useRouter()
const viewport = window.matchMedia('(max-width: 1279px)')
const compact = ref(viewport.matches)
function resizePage() {
  compact.value = viewport.matches
  selectedIds.value = []
}
viewport.addEventListener('change', resizePage)
onBeforeUnmount(() => viewport.removeEventListener('change', resizePage))

const loading = ref(false)
const users = ref([])
const selectedIds = ref([])
const dialogVisible = ref(false)
const isEdit = ref(false)
const submitting = ref(false)
const formRef = ref(null)

const filters = reactive({
  search: '',
  level: '',
  status: '',
  channel_type: ''
})

// §3.1 cursor pagination state.
//   cursorStack[0] is '' (first page). The last entry is the cursor that
//   produced the *currently displayed* page. nextCursor comes from the
//   previous server response. See components/CursorPagination.vue.
const pagination = reactive({
  cursorStack: [''],
  nextCursor: '',
  total: 0,
  limit: 20
})

const sort = reactive({
  field: 'created_at',
  order: 'desc'
})

const form = reactive({
  id: null,
  username: '',
  phone: '',
  email: '',
  password: '',
  level: 'V1',
  device_count: 0,
  channel_type: '全球',
  status: true
})

const applied = ref(null)
const failed = ref(false)
const mutation = ref(false)
let request = 0
let original = null
let levelTargets = []

const rules = computed(() => ({
  username: [{ required: true, whitespace: true, message: t('userMgmt.usernameRequired'), trigger: 'blur' }],
  password: [
    { required: !isEdit.value, message: t('userMgmt.passRequired'), trigger: 'blur' },
    { trigger: 'blur', validator: (_, value, done) => {
      const size = new TextEncoder().encode(value || '').length
      const valid = !value || (size >= 8 && size <= 72 && /\p{L}/u.test(value) && /\p{Nd}/u.test(value))
      done(valid ? undefined : new Error(t('management.passwordHint')))
    } },
  ],
  email: [{ type: 'email', trigger: 'blur', message: t('management.emailInvalid') }],
  device_count: [{ type: 'integer', min: 0, required: true, message: t('management.deviceCountInvalid'), trigger: 'change' }],
}))

function saveError(e) {
  const label = {
    USERNAME_EXISTS: 'usernameExists', EMAIL_EXISTS: 'emailExists', PHONE_EXISTS: 'phoneExists',
    PASSWORD_WEAK: 'passwordHint', PHONE_INVALID: 'phoneInvalid', USER_NOT_FOUND: 'staleUser',
  }[e.code]
  return t('management.' + (label || 'saveFailed'))
}

function formatDate(dateStr) {
  return dateStr ? new Date(dateStr).toLocaleString(locale.value) : '—'
}

function channelName(value) {
  if (value === '全球') return t('userMgmt.channelGlobal')
  if (value === '中国大陆') return t('userMgmt.channelChina')
  return value || t('management.channelUnknown')
}

function toggleOrder() {
  sort.order = sort.order === 'asc' ? 'desc' : 'asc'
  resetCursorAndReload()
}

function selectOne(id, active) {
  selectedIds.value = active ? [...selectedIds.value, id] : selectedIds.value.filter(v => v !== id)
}

function getLevelType(level) {
  return { V1: '', V2: 'success', V3: 'warning', V4: 'danger', V5: 'info' }[level] || ''
}

function currentQuery() {
  return { ...filters, search: filters.search.trim(), sort: sort.field, order: sort.order }
}

// Publish a page and its cursor together. A late response cannot replace rows
// or carry selection into another filter; deletion backs off an empty last page.
async function loadUsers(stack = pagination.cursorStack, query = applied.value || currentQuery(), limit = pagination.limit) {
  const seq = ++request
  loading.value = true
  const path = [...stack]
  try {
    let rows, data
    for (;;) {
      data = await getUsers({ ...query, cursor: path.at(-1), limit })
      if (seq !== request) return
      rows = data.items
      if (rows.length || path.length === 1) break
      path.pop()
    }
    users.value = rows
    selectedIds.value = []
    applied.value = query
    Object.assign(pagination, { cursorStack: path, nextCursor: data.next_cursor || '', total: data.total, limit })
    failed.value = false
  } catch {
    if (seq !== request) return
    failed.value = true
    selectedIds.value = []
  } finally {
    if (seq === request) loading.value = false
  }
}

function resetCursorAndReload() {
  loadUsers([''], currentQuery())
}

function goPrevPage() {
  if (!loading.value && pagination.cursorStack.length > 1) loadUsers(pagination.cursorStack.slice(0, -1))
}

function goNextPage() {
  if (!loading.value && pagination.nextCursor) loadUsers([...pagination.cursorStack, pagination.nextCursor])
}

function onLimitChange(n) {
  loadUsers([''], currentQuery(), n)
}

function resetFilters() {
  Object.assign(filters, { search: '', level: '', status: '', channel_type: '' })
  resetCursorAndReload()
}

function handleSortChange({ prop, order }) {
  sort.field = order ? prop : 'created_at'
  sort.order = order === 'ascending' ? 'asc' : 'desc'
  resetCursorAndReload()
}

function handleRowClick(row, column) {
  if (column?.type !== 'selection') router.push(`/users/${row.id}`)
}

function handleAdd() {
  original = null
  isEdit.value = false
  Object.assign(form, {
    id: null,
    username: '',
    phone: '',
    email: '',
    password: '',
    level: 'V1',
    device_count: 0,
    channel_type: '全球',
    status: true
  })
  dialogVisible.value = true
}

function handleEdit(row) {
  original = { ...row }
  isEdit.value = true
  Object.assign(form, {
    id: row.id,
    username: row.username,
    phone: row.phone,
    email: row.email,
    password: '',
    level: row.level,
    device_count: row.device_count,
    channel_type: row.channel_type,
    status: row.status
  })
  dialogVisible.value = true
}

async function handleSubmit() {
  if (submitting.value) return
  submitting.value = true
  try {
    const valid = await formRef.value?.validate().catch(() => false)
    if (!valid) return
    const payload = userPayload(form, original)
    if (!Object.keys(payload).length) {
      ElMessage.info(t('management.notChanged'))
      return
    }
    if (isEdit.value) {
      await updateUser(form.id, payload)
    } else {
      await createUser(payload)
    }
    ElMessage.success(t(isEdit.value ? 'userMgmt.updated' : 'userMgmt.created'))
    dialogVisible.value = false
    form.password = ''
    if (isEdit.value) await loadUsers()
    else resetCursorAndReload()
  } catch (e) {
    ElMessage.error(saveError(e))
  } finally {
    submitting.value = false
  }
}

async function perform(action, success, confirmText = '') {
  if (mutation.value || loading.value) return
  mutation.value = true
  try {
    if (confirmText) {
      await ElMessageBox.confirm(confirmText, t('common.confirm'), {
        type: 'warning', confirmButtonText: t('common.confirm'), cancelButtonText: t('common.cancel'),
      })
    }
    await action()
    ElMessage.success(t(success))
    await loadUsers()
  } catch (e) {
    if (e === 'cancel' || e === 'close') return
    ElMessage.error(saveError(e))
    await loadUsers()
  } finally {
    mutation.value = false
  }
}

function handleDelete(row) {
  return perform(() => deleteUser(row.id), 'userMgmt.deleted', t('management.removeAccount', { name: row.username }))
}

function handleStatusChange(row, status) {
  return perform(() => updateUser(row.id, { status }), 'userMgmt.statusUpdated',
    status ? '' : t('management.disableAccount', { name: row.username }))
}

function handleExport() {
  const columns = [
    { key: 'id', label: 'ID' },
    ...['username', 'phone', 'email', 'level'].map(key => ({ key, label: t('userMgmt.' + key) })),
    { key: 'device_count', label: t('userMgmt.deviceCount') },
    { key: 'channel_type', label: t('userMgmt.channelType') },
    { key: 'status', label: t('common.status') },
    { key: 'created_at', label: t('userMgmt.createdAt') },
  ]
  const rows = users.value.map(row => ({
    ...row, status: t(row.status ? 'common.enabled' : 'common.disabled'),
    channel_type: channelName(row.channel_type),
    created_at: formatDate(row.created_at),
  }))
  exportCSV(columns, rows, `users-${pagination.cursorStack.length}.csv`)
}

const levelDialogVisible = ref(false)
const selectedLevel = ref('')

function handleSelectionChange(rows) {
  selectedIds.value = rows.map(row => row.id)
}

function handleBatch(action) {
  const ids = [...selectedIds.value]
  if (!ids.length || mutation.value || loading.value) return
  if (action === 'set_level') {
    levelTargets = ids
    selectedLevel.value = ''
    levelDialogVisible.value = true
    return
  }
  const label = action === 'delete' ? 'batchDelete' : action === 'disable' ? 'batchDisable' : 'batchConfirm'
  return perform(() => batchUsers(action, ids), 'batch.success',
    t('management.' + label, { count: ids.length, action: t('batch.' + action) }))
}

function confirmBatchLevel() {
  if (!levelTargets.length || !selectedLevel.value) return
  return perform(async () => {
    await batchUsers('set_level', levelTargets, selectedLevel.value)
    levelDialogVisible.value = false
  }, 'batch.success')
}

onMounted(resetCursorAndReload)
</script>

<style scoped>
.users-page {
  width: 100%;
  padding: 20px;
  box-sizing: border-box;
}

.page-header {
  display: flex;
  justify-content: space-between;
  align-items: center;
  margin-bottom: 16px;
}

.page-header h2 {
  margin: 0;
  font-size: 24px;
  font-weight: 600;
  color: #303133;
}

.header-actions {
  display: flex;
  gap: 8px;
}

.filter-card {
  border-radius: 8px;
}

.filter-bar {
  display: flex;
  gap: 12px;
  flex-wrap: wrap;
  align-items: center;
}

.pagination-bar {
  display: flex;
  justify-content: flex-end;
  margin-top: 16px;
}

:deep(.clickable-row) {
  cursor: pointer;
}

:deep(.clickable-row:hover td) {
  color: var(--el-color-primary);
}

.batch-bar {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-top: 16px;
  padding: 10px 16px;
  background: #ecf5ff;
  border-radius: 4px;
  font-size: 13px;
}
.account-filters { display:contents }
@media (max-width:520px) {
  .account-filters { display:grid; grid-template-columns:1fr 1fr 1.15fr; gap:7px }
  .account-filters .el-select { min-width:0; width:100% !important }
  .account-filters :deep(.el-select__wrapper) { padding-inline:8px; gap:4px }
}
.contact { white-space:nowrap; overflow:hidden; text-overflow:ellipsis }
.secondary, .account-meta, .row-actions time { color:var(--muted); font-size:12px }
.small-toolbar, .identity-line, .row-actions { display:flex; align-items:center; gap:10px }
.small-toolbar { flex-wrap:wrap; padding-bottom:10px }
.small-toolbar .el-select { width:128px; margin-left:auto }
.small-toolbar .el-button { padding-inline:10px }
.small-account { padding-block:12px; border-top:1px solid var(--line); line-height:1.6; font-size:13px; overflow-wrap:anywhere }
.identity-line a { flex:1; min-width:0; font-size:15px; font-weight:600; color:var(--ink); text-decoration:none }
.identity-line .el-checkbox { margin-right:2px }
.account-meta { margin-bottom:5px; font-variant-numeric:tabular-nums }
.row-actions { margin-top:6px; flex-wrap:wrap }
.row-actions time { margin-right:auto }
.row-actions .el-button { min-height:32px }
.row-actions .el-button + .el-button { margin-left:2px }
:deep(.account-editor .el-form-item__label) { text-align:left }
@media (max-width:520px) {
  :deep(.account-editor .el-form-item) { margin-bottom:14px }
  :deep(.account-editor .el-form-item__label) { margin-bottom:3px; line-height:20px !important; height:auto !important }
  :deep(.account-editor .el-dialog__footer) { padding-top:8px }
}
</style>
