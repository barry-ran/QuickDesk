<template>
  <el-card class="activity-log" shadow="never">
    <template #header>
      <div class="card-header">
        <strong>{{t('ops.recentConnections')}}</strong>
        <small>{{ t('ops.todayReports',{n:today ?? '—'}) }}</small>
        <el-button :icon="Download" :disabled="loading||!rows.length||!!error" @click="download">{{ t('ops.exportPage') }}</el-button>
      </div>
    </template>
    <div class="filter-bar">
      <el-radio-group v-model="filters.date_range" :aria-label="t('ops.period')" @change="reload">
        <el-radio-button v-for="item in periods" :key="item[0]" :value="item[0]">{{ t(item[1]) }}</el-radio-button>
      </el-radio-group>
      <el-select v-model="filters.status" data-testid="activity-status" clearable :aria-label="t('common.status')" :placeholder="t('dashboard.filterStatus')" @change="reload">
        <el-option v-for="(item,key) in statuses" :key="key" :value="key" :label="t(item.label)"/>
      </el-select>
      <form @submit.prevent="reload">
        <el-input v-model.trim="input" maxlength="9" inputmode="numeric" :placeholder="t('dashboard.filterDevice')" clearable :prefix-icon="Search" @clear="reload"/>
        <el-button native-type="submit">{{ t('common.search') }}</el-button>
      </form>
    </div>
    <el-alert v-if="error" :title="error" type="error" :closable="false">
      <el-button link type="primary" @click="reload">{{ t('ops.retry') }}</el-button>
    </el-alert>
    <div v-else-if="small && rows.length" v-loading="loading">
      <router-link v-for="row in rows" :key="row.id" :to="'/devices/'+encodeURIComponent(row.device_id)" class="activity-mobile">
        <div><b>{{ row.device_name || row.device_id }}</b>
          <el-tag :type="statuses[row.status]?.type || 'info'">{{ t(statuses[row.status]?.label || 'common.unknown') }}</el-tag>
        </div>
        <small>{{ row.device_id }} · {{ formatTime(row.created_at,locale) }}</small>
        <small v-if="row.error_msg">{{ row.error_msg }}</small>
      </router-link>
    </div>
    <el-table v-else v-loading="loading" :data="rows" :empty-text="t('dashboard.noActivity')">
      <el-table-column :label="t('ops.deviceNameId')" min-width="164">
        <template #default="{row}">
          <router-link :to="'/devices/'+encodeURIComponent(row.device_id)">{{ row.device_name || row.device_id }}</router-link>
          <small v-if="row.device_name">{{ row.device_id }}</small>
        </template>
      </el-table-column>
      <el-table-column :label="t('common.status')" min-width="100">
        <template #default="{row}">
          <el-tag :type="statuses[row.status]?.type || 'info'" effect="light">{{ t(statuses[row.status]?.label || 'common.unknown') }}</el-tag>
        </template>
      </el-table-column>
      <el-table-column :label="t('dashboard.time')" min-width="164">
        <template #default="{row}">{{ formatTime(row.created_at,locale) }}</template>
      </el-table-column>
      <el-table-column :label="t('ops.duration')" min-width="102">
        <template #default="{row}">{{ row.duration>0 ? t('ops.durationSec',{n:row.duration}) : '—' }}</template>
      </el-table-column>
      <el-table-column :label="t('dashboard.details')" min-width="184" show-overflow-tooltip>
        <template #default="{row}">{{ row.error_msg || '—' }}</template>
      </el-table-column>
    </el-table>
    <CursorPagination :cursor-stack="stack" :limit="limit" :total="total" :next-cursor="next" :loading="loading"
      @prev="load(stack.slice(0,-1))" @next="load([...stack,next])" @update:limit="n=>{limit=n;reload()}" />
  </el-card>
</template>

<script setup>
import { ref, reactive, onMounted, onUnmounted } from 'vue'
import { useI18n } from 'vue-i18n'
import { Download, Search } from '@element-plus/icons-vue'
import { getActivity } from '../api/stats.js'
import CursorPagination from './CursorPagination.vue'
import { formatTime } from '../utils/deviceStatus.js'
import { exportCSV } from '../utils/export.js'
defineProps({today:Number})
const {t, locale}=useI18n()
const statuses={success:{type:'success',label:'common.success'}, failed:{type:'danger',label:'common.failed'}, timeout:{type:'warning',label:'ops.timeout'}}
const periods=[['today','dashboard.today'],['7days','dashboard.last7Days'],['30days','dashboard.last30Days'],['all','dashboard.allTime']]
const filters=reactive({date_range:'today',status:'',device_id:''})
const phone=window.matchMedia('(max-width:720px)')
const small=ref(phone.matches)
const resize=()=>{small.value=phone.matches}
phone.addEventListener('change',resize)
const input=ref(''), rows=ref([]), stack=ref(['']), next=ref(''), total=ref(null),limit=ref(10)
const loading=ref(false), error=ref('')
let seq=0
function reload() {
  filters.device_id=input.value
  load([''])
}
async function load(cursors) {
  const id=++seq
  loading.value=true
  error.value=''
  try {
    if (!/^\d{0,9}$/.test(filters.device_id)) throw new Error(t('ops.idDigits'))
    const res=await getActivity({...filters,limit:limit.value,cursor:cursors.at(-1)})
    if(seq!==id) return
    rows.value=res.items||res.activity||[]
    stack.value=cursors
    next.value=res.next_cursor||''
    total.value=res.total??null
  } catch (e) {
    if(seq!==id) return
    rows.value=[]
    total.value=null
    stack.value=['']
    next.value=''
    error.value=e.message
  } finally { if(seq===id) loading.value=false }
}
function download() {
  const keys=['created_at','device_id','device_name','duration','error_msg','status']
  exportCSV(keys.map(key=>({key,label:key})),rows.value,'connections.csv')
}
onMounted(reload)
onUnmounted(()=>{seq++;phone.removeEventListener('change',resize)})
defineExpose({reload})
</script>

<style scoped>
.card-header small { font-size:13px; font-weight:400; color:var(--muted) }
.card-header .el-button { margin-left:auto }
.filter-bar { margin-bottom:16px }
.filter-bar .el-select { width:140px }
.filter-bar form { display:flex; gap:8px; margin-left:auto }
.filter-bar .el-input { width:185px }
.activity-log a { color:var(--accent); text-decoration:none; font-weight:500 }
.activity-log a:hover { text-decoration:underline }
.activity-log td small { display:block; color:var(--muted); font-size:12px }
.activity-mobile { display:grid; gap:4px; padding:12px 0; border-top:1px solid var(--line); overflow-wrap:anywhere }
.activity-mobile div { display:flex; justify-content:space-between; gap:10px }
.activity-mobile small { color:var(--muted) }
@media(max-width:740px) {
  .filter-bar .el-radio-group { flex-wrap:nowrap; max-width:100%; overflow:auto }
  .filter-bar :deep(.el-radio-button__inner) { padding:8px; font-size:12px }
  .filter-bar form { width:100% }
  .filter-bar .el-input { flex:1; min-width:0 }
}
</style>
