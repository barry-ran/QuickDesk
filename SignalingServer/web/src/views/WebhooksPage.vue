<template>
  <div class="webhooks-page" v-loading="loading">
    <div class="page-header">
      <div>
        <h2>{{ t('webhooks.title') }}</h2>
        <p class="page-caption">{{ t('delivery.caption') }}</p>
      </div>
      <div class="header-actions">
        <el-button :icon="Refresh" :disabled="busy" @click="loadWebhooks">{{ t('common.refresh') }}</el-button>
        <el-button type="primary" :icon="Plus" :disabled="busy || !supported.length" @click="openEditor()">{{ t('webhooks.addWebhook') }}</el-button>
      </div>
    </div>

    <el-card shadow="never">
      <el-alert v-if="loadError || (!loading && !supported.length)" :closable="false" type="warning"
        :title="t(loadError ? 'delivery.failedLoad' : 'delivery.oldServer')" />
      <div v-if="compact && webhooks.length">
        <article v-for="row in webhooks" :key="row.id" class="hook-item">
          <div class="hook-heading">
            <strong>{{ row.name }}</strong>
            <el-switch v-model="row.enabled" :aria-label="row.name" :loading="pending==='toggle' && activeId === row.id"
              :disabled="busy || !supported.length || (!row.enabled && !row.events.some(ev => supported.includes(ev)))"
              :before-change="() => handleToggle(row)" />
          </div>
          <div class="dim">{{ target(row) }}</div>
          <small class="dim">{{ t(row.secret_set ? 'delivery.signed' : 'delivery.unsigned') }}</small>
          <div class="events">
            <el-tag v-for="ev in row.events" :key="ev" :type="supported.includes(ev)?'info':'warning'">
              {{ supported.includes(ev) ? eventTitle(ev) : t('delivery.legacy') + ' · ' + ev }}
            </el-tag>
          </div>
          <span v-if="row.last_triggered" :class="row.last_status>=200 && row.last_status<300?'positive':'negative'">
            {{ row.last_status ? 'HTTP '+row.last_status : t('delivery.unavailable') }} · {{ new Date(row.last_triggered).toLocaleString(locale) }}
          </span>
          <span v-else class="dim">{{ t('delivery.never') }}</span>
          <div class="ops-actions">
            <el-button type="primary" plain :disabled="busy || !row.url_fingerprint" @click="handleTest(row)">{{ t('webhooks.test') }}</el-button>
            <el-button :disabled="busy || !supported.length" @click="openEditor(row)">{{ t('common.edit') }}</el-button>
            <el-button type="danger" link :disabled="busy" @click="handleDelete(row)">{{ t('common.delete') }}</el-button>
          </div>
        </article>
      </div>
      <el-empty v-else-if="!webhooks.length && !loading && supported.length" :description="t('common.noData')" />
      <el-table v-else-if="webhooks.length" :data="webhooks" row-key="id" stripe>
        <el-table-column :label="t('delivery.destination')" min-width="215">
          <template #default="{ row }">
            <strong>{{ row.name }}</strong>
            <div class="dim" :title="t('delivery.masked')">{{ target(row) }}</div>
            <small class="dim">{{ t(row.secret_set ? 'delivery.signed' : 'delivery.unsigned') }}</small>
          </template>
        </el-table-column>
        <el-table-column :label="t('webhooks.events')" min-width="180">
          <template #default="{ row }">
            <div class="events">
              <el-tag v-for="ev in row.events" :key="ev" size="small" :title="ev"
                :type="supported.includes(ev) ? 'info' : 'warning'">
                {{ supported.includes(ev) ? eventTitle(ev) : t('delivery.legacy') + ' · ' + ev }}
              </el-tag>
              <span v-if="!row.events.length" class="dim">{{ t('delivery.noEvents') }}</span>
            </div>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.status')" width="80">
          <template #default="{ row }">
            <el-switch v-model="row.enabled" :aria-label="row.name" :loading="pending === 'toggle' && activeId === row.id"
              :disabled="busy || !supported.length || (!row.enabled && !row.events.some(ev => supported.includes(ev)))"
              :before-change="() => handleToggle(row)" />
          </template>
        </el-table-column>
        <el-table-column :label="t('delivery.last')" min-width="153">
          <template #default="{ row }">
            <template v-if="row.last_triggered">
              <el-tag :type="row.last_status >= 200 && row.last_status < 300 ? 'success' : 'danger'" size="small">
                {{ row.last_status ? 'HTTP ' + row.last_status : t('delivery.unavailable') }}
              </el-tag>
              <div class="dim">{{ new Date(row.last_triggered).toLocaleString(locale) }}</div>
            </template>
            <span v-else class="dim">{{ t('delivery.never') }}</span>
          </template>
        </el-table-column>
        <el-table-column :label="t('common.operation')" width="180" fixed="right">
          <template #default="{ row }">
            <el-button link type="primary" :disabled="busy || !row.url_fingerprint" :loading="pending === 'test' && activeId === row.id"
              @click="handleTest(row)">{{ t('webhooks.test') }}</el-button>
            <el-button link type="primary" :disabled="busy || !supported.length" @click="openEditor(row)">{{ t('common.edit') }}</el-button>
            <el-button link type="danger" :disabled="busy" @click="handleDelete(row)">{{ t('common.delete') }}</el-button>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <el-dialog v-model="dialogVisible" :title="isEdit ? t('webhooks.editWebhook') : t('webhooks.addWebhook')"
      width="555px" destroy-on-close :show-close="!submitting" :close-on-click-modal="false"
      :close-on-press-escape="!submitting" @closed="resetEditor">
      <el-form :model="form" label-position="top" :disabled="submitting" @submit.prevent="handleSubmit">
        <el-form-item :label="t('webhooks.name')">
          <el-input v-model="form.name" maxlength="100" />
        </el-form-item>
        <el-form-item label="URL">
          <div v-if="isEdit" class="dim">{{ form.target }} · {{ t('delivery.masked') }}</div>
          <el-input v-model="form.url" :placeholder="isEdit ? t('delivery.keepURL') : 'https://example.com/webhook'"
            maxlength="500" autocomplete="off" />
          <small class="dim">{{ t('delivery.urlHint') }}</small>
        </el-form-item>
        <el-form-item :label="t('delivery.secret')">
          <el-input v-model="form.secret" type="password" show-password autocomplete="new-password"
            :disabled="form.clearSecret" maxlength="200" :placeholder="t(form.hasSecret ? 'delivery.keepSecret' : 'delivery.secretHint')" />
          <el-checkbox v-if="form.hasSecret" v-model="form.clearSecret">{{ t('delivery.clearSecret') }}</el-checkbox>
        </el-form-item>
        <el-form-item :label="t('webhooks.events')">
          <el-checkbox-group v-model="form.events" class="event-options">
            <el-checkbox v-for="ev in supported" :key="ev" :value="ev">
              {{ eventTitle(ev) }} <small class="dim">{{ ev }}</small>
            </el-checkbox>
          </el-checkbox-group>
          <div v-if="legacy.length" class="legacy">
            <small>{{ t('delivery.legacyHint') }}</small>
            <div class="events">
              <el-tag v-for="ev in legacy" :key="ev" type="warning" :closable="!submitting"
                @close="form.events = form.events.filter(item => item !== ev)">{{ ev }}</el-tag>
            </div>
          </div>
        </el-form-item>
        <el-form-item :label="t('common.enabled')">
          <el-switch v-model="form.enabled" />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button :disabled="submitting" @click="dialogVisible = false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" @click="handleSubmit" :loading="submitting">{{ t('common.confirm') }}</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { useCompact } from '../composables/useCompact.js'
import { ref, reactive, onMounted, computed } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Plus, Refresh } from '@element-plus/icons-vue'
import { getWebhooks, createWebhook, updateWebhook, deleteWebhook, testWebhook, webhookChanges, webhookEvents } from '../api/webhooks.js'

const { t, locale } = useI18n()
const compact = useCompact(1000)
const loading = ref(false)
const loadError = ref(false)
const webhooks = ref([])
const supported = ref([])
const dialogVisible = ref(false)
const submitting = ref(false)
const pending = ref('')
const activeId = ref(null)
const busy = computed(() => loading.value || !!pending.value || submitting.value)
const form = reactive({ events: [] })
const isEdit = computed(() => !!form.id)
const legacy = computed(() => form.events.filter(ev => !supported.value.includes(ev)))
const labels = {
  'device.online.changed': 'online', 'device.secret.rotated': 'rotated',
  'turn.config.changed': 'turn', 'session.revoked': 'revoked'
}
const eventTitle = ev => Object.hasOwn(labels, ev) ? t('delivery.' + labels[ev]) : ev
const target = row => [row.url, row.url_fingerprint || '#' + row.id].filter(Boolean).join(' · ')

function receiver(row) {
  // Legacy responses can contain a complete URL and signing secret.
  let origin = ''
  try { origin = new URL(row.url).origin } catch { /* malformed legacy URL */ }
  return {
    id: row.id, name: row.name, enabled: row.enabled, events: webhookEvents(row.events),
    url: origin, url_fingerprint: row.url_fingerprint, secret_set: !!(row.secret_set || row.secret),
    last_status: row.last_status, last_triggered: row.last_triggered
  }
}

async function loadWebhooks() {
  loading.value = true
  try {
    const data = await getWebhooks()
    supported.value = webhookEvents(data.supported_events)
    webhooks.value = (data.items || data.webhooks || []).map(receiver)
    loadError.value = false
  } catch {
    loadError.value = true
  } finally {
    loading.value = false
  }
}

function resetEditor() {
  Object.assign(form, { id: null, name: '', url: '', secret: '', events: [], enabled: true,
    target: '', hasSecret: false, clearSecret: false })
}

function openEditor(row) {
  resetEditor()
  if (row) Object.assign(form, {
    id: row.id, name: row.name, target: target(row), hasSecret: row.secret_set,
    events: [...row.events], enabled: row.enabled
  })
  dialogVisible.value = true
}

async function handleSubmit() {
  if (submitting.value) return
  const changes = webhookChanges(form)
  if (!changes.name || (!isEdit.value && !changes.url) || !changes.events.some(ev => supported.value.includes(ev))) {
    ElMessage.warning(t('delivery.invalid'))
    return
  }
  submitting.value = true
  try {
    const data = isEdit.value ? await updateWebhook(form.id, changes) : await createWebhook(changes)
    const saved = receiver(data)
    if (isEdit.value) webhooks.value = webhooks.value.map(row => row.id === saved.id ? saved : row)
    else webhooks.value.unshift(saved)
    dialogVisible.value = false
    ElMessage.success(t('common.success'))
  } catch (e) {
    ElMessage.error(t(e.code === 'WEBHOOK_URL_INVALID' ? 'delivery.blocked' : 'delivery.failedSave'))
  } finally {
    submitting.value = false
  }
}

async function handleToggle(row) {
  if (busy.value) return false
  activeId.value = row.id
  pending.value = 'toggle'
  try {
    const saved = await updateWebhook(row.id, { enabled: !row.enabled })
    if (saved?.enabled !== !row.enabled) throw new Error()
    return true
  } catch {
    ElMessage.error(t('delivery.failedSave'))
    return false
  } finally {
    pending.value = ''
  }
}

async function handleTest(row) {
  activeId.value = row.id
  pending.value = 'test'
  try {
    await ElMessageBox.confirm(t('delivery.test', { name: row.name, target: target(row) }), t('webhooks.test'),
      { confirmButtonText: t('delivery.submitTest'), cancelButtonText: t('common.cancel') })
    const result = await testWebhook(row.id, row.url_fingerprint)
    row.last_status = result.http_status
    row.last_triggered = result.last_triggered
    if (result.delivered) ElMessage.success(t('delivery.delivered', { status: result.http_status }))
    else if (result.http_status) ElMessage.error(t('delivery.failed', { status: result.http_status }))
    else ElMessage.error(t('delivery.' + (['blocked', 'timeout', 'network'].includes(result.reason) ? result.reason : 'failedTest')))
    if (!result.recorded) ElMessage.warning(t('delivery.notRecorded'))
  } catch (e) {
    if (e !== 'cancel' && e !== 'close') ElMessage.error(t(e.code === 'WEBHOOK_CHANGED' ? 'delivery.changed' : 'delivery.failedTest'))
  } finally {
    pending.value = ''
  }
}

async function handleDelete(row) {
  pending.value = 'delete'
  try {
    await ElMessageBox.confirm(t('delivery.remove', { name: row.name, target: target(row) }), t('common.tip'), { type: 'warning' })
    await deleteWebhook(row.id)
    ElMessage.success(t('common.success'))
    webhooks.value = webhooks.value.filter(item => item.id !== row.id)
  } catch (e) {
    if (e !== 'cancel' && e !== 'close') ElMessage.error(t('delivery.failedDelete'))
  } finally {
    pending.value = ''
  }
}

onMounted(loadWebhooks)
</script>

<style scoped>
.hook-item { display:grid; gap:7px; overflow-wrap:anywhere; padding:12px 0 }
.hook-item + .hook-item { border-top:1px solid var(--line) }
.hook-item .ops-actions { margin-top:6px }
.hook-heading { display:flex; gap:12px; justify-content:space-between; align-items:center }
.hook-item .el-tag { white-space:normal; height:auto; max-width:100%; padding:4px 8px }

.events { display:flex; flex-wrap:wrap; gap:5px }
.events .el-tag { white-space:normal; height:auto; line-height:1.45; overflow-wrap:anywhere }
.event-options { display:grid; gap:6px }
.event-options .el-checkbox { height:auto; min-height:26px; white-space:normal; margin-right:0 }
.event-options small { display:inline-block; margin-left:4px }
.legacy { width:100%; color:var(--el-color-warning-dark-2); line-height:1.5; margin-top:10px }
.legacy .events { margin-top:6px }
.el-form-item .dim { line-height:1.5; margin-block:4px }
.dim { font-size:12px }
</style>
