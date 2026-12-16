<template>
  <div class="ops-page device-list-page">
    <div class="page-header">
      <div>
        <h2>{{ t('nav.devices') }} <span v-if="total != null" class="count">{{ total.toLocaleString(locale) }}</span></h2>
        <p class="page-caption">{{ t('ops.presenceHint') }}</p>
      </div>
      <div class="ops-actions">
        <el-button :icon="Download" :disabled="!rows.length || busy || !!error" @click="download">{{ t('ops.exportPage') }}</el-button>
        <el-button :icon="Refresh" type="primary" :loading="loading" :disabled="acting" @click="refresh">{{ t('common.refresh') }}</el-button>
      </div>
    </div>
    <section ref="surface" class="surface">
      <div class="device-tools">
        <div class="ops-actions">
          <el-radio-group v-model="filters.online" :aria-label="t('devices.filterOnline')" @change="resetPage">
            <el-radio-button value="">{{ t('ops.allDevices') }}</el-radio-button>
            <el-radio-button value="true">{{ t('devices.online') }}</el-radio-button>
            <el-radio-button value="false">{{ t('devices.offline') }}</el-radio-button>
          </el-radio-group>
          <el-select v-model="filters.os" clearable class="short-field" :placeholder="t('devices.os')" :aria-label="t('devices.os')" @change="resetPage">
            <el-option v-for="os in ['Windows','macOS','Android','Linux','iOS','Unknown']" :key="os" :value="os" :label="os === 'Unknown' ? t('common.unknown') : os" />
          </el-select>
          <el-select v-model="filters.group_id" clearable filterable class="short-field" :placeholder="t('nav.deviceGroups')"
            :aria-label="t('nav.deviceGroups')" @change="resetPage" @visible-change="open => open && groupsError && loadGroups()">
            <el-option v-for="g in groups" :key="g.id" :label="g.name" :value="g.id" />
            <template #empty><div class="select-empty">{{ groupsError || t('deviceGroups.noGroups') }}</div></template>
          </el-select>
          <el-button v-if="hasFilters" link type="primary" @click="clearFilters">{{ t('ops.filterReset') }}</el-button>
        </div>
        <form class="search-row" @submit.prevent="resetPage">
          <el-input v-model="search" :placeholder="t('devices.searchPlaceholder')" :prefix-icon="Search" :aria-label="t('devices.searchPlaceholder')" clearable @clear="resetPage"/>
          <el-button native-type="submit">{{ t('common.search') }}</el-button>
        </form>
      </div>
      <div v-if="selected.length" class="selection-bar ops-actions">
        <b>{{ t('batch.selected',{count:selected.length}) }}</b>
        <el-button :disabled="busy" @click="chooseGroup('assign_group')">{{ t('batch.assignGroup') }}</el-button>
        <el-button :disabled="busy" @click="chooseGroup('remove_group')">{{ t('batch.removeGroup') }}</el-button>
        <el-button type="danger" plain :disabled="busy" @click="deleteSelected">{{ t('batch.delete') }}</el-button>
        <el-button link @click="selectionClear">{{ t('ops.cancelSelection') }}</el-button>
      </div>
      <div v-else class="list-info">
        <span>{{ lastUpdated ? t('ops.refreshAt', {time:lastUpdated.toLocaleTimeString(locale,{hour12:false})}) : '—' }}</span>
        <div class="sort-picker">
          <el-icon><Sort /></el-icon>
          <el-select data-testid="device-order" v-model="sortKey" size="small" :aria-label="t('ops.sort')" @change="sortFromPicker">
            <el-option v-for="item in sortOptions" :key="item.value" :label="item.label" :value="item.value" />
          </el-select>
        </div>
      </div>
      <el-result v-if="error" icon="warning" :title="t(stale?'ops.newSnapshot':'ops.readError')" :sub-title="error">
        <template #extra><el-button @click="stale ? resetPage() : load(retryStack)">{{ t(stale?'ops.pageOne':'ops.retry') }}</el-button></template>
      </el-result>
      <template v-else>
        <div ref="viewport" v-loading="loading" class="device-table">
          <el-table v-if="!compact" ref="table" :data="rows" :max-height="tableHeight" :default-sort="initialSort" row-key="device_id"
            @selection-change="onSelection" @sort-change="sortFromHeader" @row-click="rowClick" row-class-name="clickable-row">
            <el-table-column type="selection" width="48" align="center" />
            <el-table-column prop="device_id" :label="t('ops.deviceNameId')" min-width="190" sortable="custom">
              <template #default="{ row }">
                <router-link :to="detail(row)" class="device-name" @click.stop>{{ row.device_name || t('ops.unnamed') }}</router-link>
                <div class="device-id">{{ row.device_id }}</div>
              </template>
            </el-table-column>
            <el-table-column prop="online" :label="t('devices.status')" min-width="112" sortable="custom" :sort-orders="['descending','ascending',null]">
              <template #default="{ row }">
                <span :class="['state-label', { online:row.online }]">{{ t(stateKey(row)) }}</span>
              </template>
            </el-table-column>
            <el-table-column prop="os" :label="t('devices.os')" sortable="custom" min-width="135" show-overflow-tooltip>
              <template #default="{ row }">{{ platform(row) }}</template>
            </el-table-column>
            <el-table-column prop="app_version" :label="t('devices.appVersion')" width="115" sortable="custom" show-overflow-tooltip />
            <el-table-column :label="t('ops.signalHealth')" min-width="167">
              <template #default="{ row }">
                <div class="status-detail">{{ row.online ? t('ops.heartbeatOk') : t(reasonKey(row.offline_reason)) }}</div>
                <div class="device-id">WS {{ row.presence?.ws_count ?? '—' }} · {{ row.presence?.heartbeat ? t('ops.heartbeatPresent') : t('ops.heartbeatAbsent') }}</div>
              </template>
            </el-table-column>
            <el-table-column prop="last_seen_at" :label="t('devices.lastSeen')" min-width="156" sortable="custom">
              <template #default="{ row }">{{ formatTime(row.last_seen_at,locale) }}</template>
            </el-table-column>
            <el-table-column width="52" align="center">
              <template #default="{ row }"><router-link :to="detail(row)" class="open-row" :aria-label="t('devices.detail')+' '+row.device_id" @click.stop><el-icon><ArrowRight /></el-icon></router-link></template>
            </el-table-column>
            <template #empty>{{ hasFilters ? t('ops.noMatch') : t('deviceList.noDevices') }}</template>
          </el-table>
          <div v-else class="compact-devices">
            <div v-for="row in rows" :key="row.device_id" class="compact-row">
              <el-checkbox :model-value="selected.includes(row.device_id)" :aria-label="row.device_id" @change="toggle(row.device_id)" />
              <router-link :to="detail(row)">
                <div class="compact-title"><strong>{{ row.device_name || t('ops.unnamed') }}</strong><span :class="['state-label',{online:row.online}]">{{ t(stateKey(row)) }}</span></div>
                <div>{{ row.device_id }} · {{ platform(row) }} · {{ row.app_version }}</div>
                <span>{{ formatTime(row.last_seen_at,locale) }} · {{ row.online ? t('ops.heartbeatOk') : t(reasonKey(row.offline_reason)) }}</span>
              </router-link>
            </div>
            <el-empty v-if="!rows.length" :description="hasFilters ? t('ops.noMatch') : t('deviceList.noDevices')"/>
          </div>
        </div>
        <CursorPagination :cursor-stack="stack" :next-cursor="next" :total="total" :limit="limit" :loading="busy"
          @prev="load(stack.slice(0,-1))" @next="load([...stack,next])" @update:limit="changeLimit" />
      </template>
    </section>

    <el-dialog v-model="groupOpen" :title="t(groupOp==='assign_group'?'batch.assignGroup':'batch.removeGroup')" width="420px" destroy-on-close>
      <p>{{ t('ops.groupTargets',{count:targets.length}) }}</p>
      <el-select v-model="groupId" :placeholder="t('deviceGroups.filterGroup')" filterable>
        <el-option v-for="g in groups" :key="g.id" :label="g.name" :value="g.id" />
      </el-select>
      <template #footer>
        <el-button :disabled="acting" @click="groupOpen=false">{{ t('common.cancel') }}</el-button>
        <el-button type="primary" :loading="acting" :disabled="!groupId" @click="mutate(groupOp,targets,groupId)">{{ t('common.confirm') }}</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { computed, ref, reactive, onMounted, onUnmounted, nextTick } from 'vue'
import { useI18n } from 'vue-i18n'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Refresh, Search, Download, Sort, ArrowRight } from '@element-plus/icons-vue'
import { getDevices, batchDevices } from '../api/admin_device.js'
import { getGroups } from '../api/device_groups.js'
import { exportCSV } from '../utils/export.js'
import { formatTime, reasonKey, stateKey } from '../utils/deviceStatus.js'
import CursorPagination from '../components/CursorPagination.vue'

const { t, locale } = useI18n()
const route = useRoute()
const router = useRouter()
const cached = history.state?.deviceList
const media = window.matchMedia('(max-width: 1050px)')
const compact = ref(media.matches)
const surface=ref(null), viewport=ref(null), tableHeight=ref(500)
function measure() {
  if (!viewport.value || compact.value) return
  const main = viewport.value.closest('main')
  const offset = viewport.value.getBoundingClientRect().top + (main?.scrollTop || 0)
  tableHeight.value = Math.max(320, Math.floor(window.innerHeight - offset - 81))
}
const observer = new ResizeObserver(measure)
const rows = ref([]), table = ref(), selected = ref([]), groups = ref([])
const stale=ref(false)
const loading = ref(false), acting = ref(false), error = ref(''), groupsError = ref('')
const busy = computed(() => loading.value || acting.value)
const lastUpdated = ref(null)
const filters = reactive(cached?.filters || {
  search:'', os:'', online:['true','false'].includes(route.query.online) ? route.query.online : '',
  group_id:Number(route.query.group_id) || undefined
})
const search = ref(filters.search)
const hasFilters = computed(() => !!(filters.os || filters.online || filters.group_id || search.value))
const sortKey = ref(cached?.sort || 'online:desc')
const sortOptions = computed(() => {
  const choices = [
    ['online:desc',t('ops.onlineFirst')], ['online:asc',t('ops.offlineFirst')],
    ['last_seen_at:desc',t('ops.lastFirst')], ['created_at:desc',t('ops.newFirst')],
    ['created_at:asc',t('ops.oldFirst')], ['device_name:asc',t('ops.nameSort')]
  ]
  if (!choices.some(([k]) => k === sortKey.value)) {
    const [prop,order] = sortKey.value.split(':')
    const key = {device_id:'deviceId',os:'os',app_version:'appVersion',last_seen_at:'lastSeen'}[prop]
    choices.push([sortKey.value, t('devices.'+key) + (order === 'asc' ? ' ↑' : ' ↓')])
  }
  return choices.map(([value,label])=>({value,label}))
})
const initialSort = computed(()=>{
  const [prop, order] = sortKey.value.split(':')
  return {prop,order:order==='asc'?'ascending':'descending'}
})
const stack=ref(cached?.stack || ['']), next=ref(''), total=ref(null), limit=ref(cached?.limit || 20)
let sequence = 0
let syncing = false
let retryStack = ['']
const detail = row => '/devices/' + encodeURIComponent(row.device_id)
const platform = row => [row.os || t('common.unknown'),row.os_version].filter(Boolean).join(' ')

function remember() {
  const state = {filters:{...filters},sort:sortKey.value,stack:[...stack.value],limit:limit.value}
  history.replaceState({...history.state,deviceList:state},'')
}
async function load(cursors) {
  const seq = ++sequence
  const [sort, order] = sortKey.value.split(':')
  loading.value = true
  stale.value = false
  retryStack = [...cursors]
  error.value = ''
  try {
    const data = await getDevices({...filters,sort,order,limit:limit.value,cursor:cursors.at(-1)})
    if (seq !== sequence) return
    if (!Array.isArray(data?.items)) throw new Error(t('ops.invalidReply'))
    if (!data.items.length && cursors.length > 1) return load([''])
    selectionClear()
    rows.value = data.items
    total.value = data.total ?? null
    next.value = data.next_cursor || ''
    stack.value = [...cursors]
    lastUpdated.value = new Date()
    remember()
    await nextTick()
    if (sequence !== seq) return
    measure()
    table.value?.setScrollTop(0)
    if (compact.value) surface.value?.closest('main')?.scrollTo({top:0})
  } catch(e) {
    if (seq !== sequence) return
    selectionClear()
    rows.value = []
    total.value = null
    next.value = ''
    stale.value = e.code === 'DEVICE_LIST_CHANGED'
    error.value = stale.value ? t('ops.listChanged') :
      e.code?.toLowerCase() === 'presence_unavailable' ? t('ops.noStatusService') : e.message
  } finally {
    if (seq === sequence) loading.value = false
  }
}
function resetPage() {
  filters.search=search.value.trim()
  selectionClear()
  load([''])
}
function refresh() { resetPage() }
function clearFilters() {
  Object.assign(filters,{search:'',online:'',os:'',group_id:undefined})
  search.value=''
  resetPage()
}
function changeLimit(value) { limit.value=value; resetPage() }
function sortFromPicker() {
  syncing=true
  const {prop,order} = initialSort.value
  if (['created_at','device_name'].includes(prop)) table.value?.clearSort()
  else table.value?.sort(prop, order)
  nextTick(()=>{syncing=false})
  resetPage()
}
function sortFromHeader({prop, order}) {
  if (syncing) return
  sortKey.value = order && prop ? prop+':'+(order==='ascending'?'asc':'desc') : 'created_at:desc'
  resetPage()
}
function rowClick(row,column,event) {
  if (column?.type !== 'selection' && !event.target.closest('button,a,input,.el-checkbox')) router.push(detail(row))
}
function onSelection(list) { selected.value=list.map(row=>row.device_id) }
function selectionClear() { table.value?.clearSelection(); selected.value=[] }
function toggle(id) { selected.value=selected.value.includes(id) ? selected.value.filter(i=>i!==id) : [...selected.value,id] }
function resize() { selectionClear(); compact.value=media.matches }
function download() {
  const columns = ['device_id','device_name','device_uuid','os','os_version','app_version','online','presence_heartbeat','ws_count','offline_reason','last_seen_at','created_at']
  exportCSV(columns.map(key=>({key,label:key})),rows.value.map(row=>({...row,presence_heartbeat:row.presence?.heartbeat,ws_count:row.presence?.ws_count})), 'devices.csv')
}

const groupOpen=ref(false), groupOp=ref(''), groupId=ref(), targets=ref([])
async function loadGroups() {
  try {
    groups.value=(await getGroups()).items || []
    groupsError.value=''
  } catch(e) {
    groupsError.value=e.message
    groups.value=[]
  }
}
async function chooseGroup(op) {
  const ids = [...selected.value]
  acting.value=true
  try {
    await loadGroups()
    if (!groups.value.length) return ElMessage.warning(groupsError.value || t('deviceGroups.noGroups'))
    targets.value=ids
    groupId.value=op==='remove_group'?filters.group_id:undefined
    groupOp.value=op
    groupOpen.value=true
  } finally { acting.value=false }
}
async function deleteSelected() {
  const ids=[...selected.value]
  try {
    await ElMessageBox.confirm(t('ops.deleteDevices',{count:ids.length,ids:ids.slice(0,4).join(', ')+(ids.length>4?'…':'')}),
      t('batch.delete'), {type:'warning',confirmButtonText:t('common.delete'),cancelButtonText:t('common.cancel'),confirmButtonClass:'el-button--danger'})
  } catch { return }
  await mutate('delete',ids)
}
async function mutate(op,ids,group) {
  if (busy.value || !ids.length) return
  acting.value=true
  try {
    await batchDevices(op,ids,group)
    groupOpen.value=false
    ElMessage.success(t('batch.success'))
    selectionClear()
    await load([''])
  } catch(e) { ElMessage.error(e.message) }
  finally {acting.value=false}
}
onMounted(()=>{
  observer.observe(surface.value)
  window.addEventListener('resize',measure)
  media.addEventListener('change',resize)
  loadGroups()
  load(stack.value)
})
onUnmounted(()=>{
  sequence++
  observer.disconnect()
  window.removeEventListener('resize',measure)
  media.removeEventListener('change',resize)
})
</script>

<style scoped>
.device-list-page .count { color:var(--muted); font-size:15px; font-weight:500; margin-left:4px }
.surface { background:white; border:1px solid var(--line); border-radius:12px; overflow:hidden }
.device-tools,.list-info { display:flex; justify-content:space-between; align-items:center; gap:12px; flex-wrap:wrap }
.device-tools { padding:18px 18px 13px }
.short-field { width:142px }
.search-row { display:flex; align-items:center; gap:8px; flex:1 1 250px; max-width:360px }
.search-row .el-input { min-width:0 }
.list-info,.selection-bar { padding:5px 18px 12px; color:var(--muted); font-size:13px; min-height:46px }
.selection-bar { color:var(--accent) }
.sort-picker { display:flex; align-items:center; gap:6px; color:var(--accent) }
.sort-picker .el-select { width:151px }
.sort-picker :deep(.el-select__wrapper) { min-height:29px; font-size:13px }
.device-table { min-height:120px }
.device-name,.open-row { color:var(--ink); font-weight:600; text-decoration:none }
.device-name { display:block; white-space:nowrap; text-overflow:ellipsis; overflow:hidden }
.device-name:hover { color:var(--accent) }
.open-row { font-size:16px; color:var(--muted); padding:4px }
.device-id { font-size:12px; color:var(--muted); margin-top:3px }
.state-label { display:inline-flex; align-items:center; gap:7px; color:#596a80; white-space:nowrap }
.state-label::before { content:""; height:7px; width:7px; border-radius:50%; background:#98a6ba }
.state-label.online { color:var(--el-color-success) }
.state-label.online::before { background:#14a377 }
.status-detail { color:#43536a; font-size:13px }
:deep(.clickable-row) { cursor:pointer }
.surface .cursor-pagination { margin:0; padding:13px 16px }
.compact-row { display:flex; align-items:flex-start; padding:12px 16px; border-top:1px solid var(--line); gap:12px }
.compact-row a { min-width:0; flex:1; font-size:13px; color:var(--muted); text-decoration:none }
.compact-title { display:flex; align-items:center; gap:15px; justify-content:space-between; margin-bottom:4px }
.compact-title strong { color:var(--ink); font-size:14px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis }
.select-empty { color:var(--muted); padding:12px }
@media(max-width:650px) {
  .device-tools { padding:14px; gap:9px }
  .device-tools .ops-actions,.search-row { width:100%; max-width:none }
  .short-field { flex:1; min-width:115px }
  .device-tools .el-radio-group { width:100%; display:grid; grid-template-columns:repeat(3,1fr) }
  .device-tools :deep(.el-radio-button__inner) { width:100%; padding:8px }
  .list-info,.selection-bar { padding:2px 14px 12px }
  .list-info { font-size:12px }
  .sort-picker .el-select { width:124px }
}
</style>
