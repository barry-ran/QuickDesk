<template>
  <div class="group-page" v-loading="loading">
    <div class="page-header">
      <h2>{{ t('deviceGroups.title') }}</h2>
      <div class="header-actions">
        <el-button :icon="Refresh" size="small" :disabled="loading || removing" @click="loadGroups">{{ t('management.refresh') }}</el-button>
        <el-button type="primary" :icon="Plus" size="small" :disabled="loading || removing" @click="openEditor()">{{ t('deviceGroups.addGroup') }}</el-button>
      </div>
    </div>

    <el-card shadow="never">
      <div class="group-toolbar">
        <el-input v-model="search" :prefix-icon="Search" :placeholder="t('management.groupSearch')"
          :aria-label="t('management.groupSearch')" clearable />
        <span v-if="!failed">{{ t('management.groupCount', { count: rows.length }) }}</span>
      </div>

      <el-empty v-if="failed" :description="t('management.loadingFailed')">
        <el-button @click="loadGroups">{{ t('management.retry') }}</el-button>
      </el-empty>
      <el-empty v-else-if="!rows.length && !loading" :description="t(query ? 'management.noMatching' : 'deviceGroups.noGroups')">
        <el-button v-if="query" @click="search = ''">{{ t('common.reset') }}</el-button>
        <el-button v-else type="primary" :icon="Plus" @click="openEditor()">{{ t('deviceGroups.addGroup') }}</el-button>
      </el-empty>
      <section v-else-if="compact" class="group-list">
        <article v-for="row in rows" :key="row.id">
          <div class="group-line">
            <strong class="group-title">
              <i :style="{ backgroundColor: row.color || defaultColor }" />
              {{ row.name }}
            </strong>
            <span class="secondary">#{{ row.id }}</span>
          </div>
          <p v-if="row.description" class="group-description">{{ row.description }}</p>
          <time class="secondary">{{ t('deviceGroups.createdAt') }} · {{ formatDate(row.created_at) }}</time>
          <div class="group-line mobile-actions">
            <router-link class="members" :to="groupRoute(row)">
              {{ row.device_count ?? '—' }} · {{ t('ops.members') }} <el-icon><ArrowRight /></el-icon>
            </router-link>
            <el-button link type="primary" :disabled="!!removing" @click="openEditor(row)">{{ t('common.edit') }}</el-button>
            <el-button link type="danger" :loading="removing === row.id" :disabled="!!removing" @click="removeGroup(row)">{{ t('common.delete') }}</el-button>
          </div>
        </article>
      </section>
      <el-table v-else :data="rows" stripe row-key="id" size="small">
        <el-table-column prop="id" label="ID" width="78" sortable />
        <el-table-column prop="name" :label="t('deviceGroups.name')" min-width="175" sortable>
          <template #default="{ row }">
            <strong class="group-title">
              <i :style="{ backgroundColor: row.color || defaultColor }" />
              {{ row.name }}
            </strong>
          </template>
        </el-table-column>
        <el-table-column prop="description" :label="t('deviceGroups.description')" min-width="200" show-overflow-tooltip>
          <template #default="{ row }">{{ row.description || '—' }}</template>
        </el-table-column>
        <el-table-column prop="device_count" :label="t('deviceGroups.deviceCount')" width="163" sortable>
          <template #default="{ row }">
            <router-link class="members" :to="groupRoute(row)">
              {{ row.device_count ?? '—' }} · {{ t('ops.members') }} <el-icon><ArrowRight /></el-icon>
            </router-link>
          </template>
        </el-table-column>
        <el-table-column prop="created_at" :label="t('deviceGroups.createdAt')" width="180" sortable>
          <template #default="{ row }">{{ formatDate(row.created_at) }}</template>
        </el-table-column>
        <el-table-column :label="t('common.operation')" width="130">
          <template #default="{ row }">
            <el-button link type="primary" size="small" :disabled="!!removing" @click="openEditor(row)">{{ t('common.edit') }}</el-button>
            <el-button link type="danger" size="small" :loading="removing === row.id" :disabled="!!removing" @click="removeGroup(row)">{{ t('common.delete') }}</el-button>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <el-dialog v-model="dialogVisible" width="min(480px, 94vw)" destroy-on-close
      :title="t(original ? 'deviceGroups.editGroup' : 'deviceGroups.addGroup')"
      :close-on-click-modal="false" :close-on-press-escape="!submitting" :show-close="!submitting">
      <el-form ref="formRef" :model="form" :rules="rules" :disabled="submitting"
        label-position="top" @submit.prevent="submit">
        <el-form-item prop="name" :label="t('deviceGroups.name')">
          <el-input v-model="form.name" autocomplete="off" maxlength="100" show-word-limit @keyup.enter.prevent="submit" />
        </el-form-item>
        <el-form-item :label="t('deviceGroups.description')">
          <el-input v-model="form.description" type="textarea" maxlength="500" show-word-limit :rows="3" />
        </el-form-item>
        <el-form-item :label="t('deviceGroups.color')">
          <el-color-picker v-model="form.color" :predefine="palette" color-format="hex" />
          <span class="color-text">{{ form.color || t('management.defaultColor') }}</span>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button :disabled="submitting" @click="dialogVisible = false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" :loading="submitting" @click="submit">{{ t('common.save') }}</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { ref, reactive, computed, onMounted, onBeforeUnmount } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { ArrowRight, Plus, Refresh, Search } from '@element-plus/icons-vue'
import { getGroups, createGroup, updateGroup, deleteGroup, groupPayload } from '../api/device_groups.js'

const { t, locale } = useI18n()
const palette = ['#2762dc', '#00897b', '#d48806', '#be4b5e', '#7754bd', '#47617d']
const defaultColor = palette[0]
const viewport = window.matchMedia('(max-width: 1100px)')
const compact = ref(viewport.matches)
function resizePage() { compact.value = viewport.matches }
viewport.addEventListener('change', resizePage)
onBeforeUnmount(() => viewport.removeEventListener('change', resizePage))

const groups = ref([])
const loading = ref(false)
const failed = ref(false)
const removing = ref(null)
const submitting = ref(false)
const dialogVisible = ref(false)
const original = ref(null)
const formRef = ref()
const form = reactive({ name: '', description: '', color: defaultColor })
const search = ref('')
const query = computed(() => search.value.trim().toLowerCase())
const rows = computed(() => {
  const needle = query.value
  if (!needle) return groups.value
  if (/^#\d+$/.test(needle)) return groups.value.filter(row => String(row.id) === needle.slice(1))
  return groups.value.filter(row => [row.name, row.description, row.id]
    .some(value => String(value ?? '').toLowerCase().includes(needle)))
})

const rules = computed(() => ({
  name: [
    { required: true, whitespace: true, message: t('management.groupRequired'), trigger: 'blur' },
    { trigger: 'blur', validator: (_, value, done) => {
      const duplicate = groups.value.some(row => row.id !== original.value?.id && row.name === value.trim())
      done(duplicate ? new Error(t('management.groupDuplicate')) : undefined)
    } },
  ],
}))

function groupRoute(row) {
  return { path: '/devices', query: { group_id: row.id } }
}

function formatDate(value) {
  return value ? new Date(value).toLocaleString(locale.value) : '—'
}

async function loadGroups() {
  if (loading.value) return
  loading.value = true
  try {
    groups.value = (await getGroups()).items
    failed.value = false
  } catch {
    failed.value = true
  } finally {
    loading.value = false
  }
}

function openEditor(row = null) {
  original.value = row
  form.name = row?.name || ''
  form.description = row?.description || ''
  form.color = row ? row.color || null : defaultColor
  dialogVisible.value = true
}

function reportFailure(error) {
  const label = error.code === 'GROUP_NAME_REQUIRED' ? 'groupRequired'
    : error.status === 409 ? 'groupDuplicate'
    : error.status === 404 ? 'groupMissing' : 'saveFailed'
  ElMessage.error(t('management.' + label))
}

async function submit() {
  if (submitting.value) return
  submitting.value = true
  try {
    if (!await formRef.value.validate().catch(() => false)) return
    const payload = groupPayload(form, original.value)
    if (!Object.keys(payload).length) {
      ElMessage.info(t('management.notChanged'))
      return
    }
    const saved = original.value
      ? await updateGroup(original.value.id, payload)
      : await createGroup(payload)
    if (saved && payload.description === '' && saved.description) {
      ElMessage.warning(t('management.groupOutdated'))
      return
    }
    dialogVisible.value = false
    search.value = ''
    ElMessage.success(t('common.success'))
    await loadGroups()
  } catch (error) {
    reportFailure(error)
    if (error.status === 404) await loadGroups()
  } finally {
    submitting.value = false
  }
}

async function removeGroup(row) {
  if (removing.value) return
  removing.value = row.id
  try {
    const message = t('management.groupDelete', {
      name: row.name, id: row.id, count: row.device_count ?? '—',
    })
    await ElMessageBox.confirm(message, t('management.deleteGroup'), {
      type: 'warning', confirmButtonText: t('common.delete'), cancelButtonText: t('common.cancel'),
      confirmButtonClass: 'el-button--danger',
    })
    await deleteGroup(row.id)
    ElMessage.success(t('common.success'))
    await loadGroups()
  } catch (error) {
    if (error === 'cancel' || error === 'close') return
    reportFailure(error)
    if (error.status === 404) await loadGroups()
  } finally {
    removing.value = null
  }
}

onMounted(loadGroups)
</script>

<style scoped>
.group-page { width:100%; min-width:0 }
.page-header, .group-line, .group-toolbar { display:flex; align-items:center; justify-content:space-between; gap:10px }
.group-toolbar { margin-bottom:16px; font-size:13px; color:var(--muted) }
.group-toolbar .el-input { width:min(350px, 80%); flex:0 1 350px }
.group-toolbar span, .secondary { color:var(--muted); font-size:12px; white-space:nowrap }
.group-title { display:flex; align-items:center; gap:9px; min-width:0; font-weight:600; overflow-wrap:anywhere; color:var(--ink) }
.group-title i { flex-shrink:0; width:4px; height:16px; border-radius:3px }
.members { display:inline-flex; align-items:center; gap:4px; color:var(--accent); text-decoration:none; font-variant-numeric:tabular-nums }
.members:hover { text-decoration:underline }
.group-list article { font-size:13px; line-height:1.6; border-top:1px solid var(--line); padding:12px 0 6px }
.group-list strong { font-size:15px }
.group-description { margin:6px 0; white-space:pre-wrap; overflow-wrap:anywhere }
.mobile-actions { margin-top:6px; flex-wrap:wrap }
.mobile-actions .members { margin-right:auto }
.mobile-actions .el-button, .mobile-actions .members { min-height:32px }
.color-text { margin-left:12px; color:var(--muted); font-size:13px }
</style>
