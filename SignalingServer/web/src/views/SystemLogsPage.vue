<template>
  <div class="system-logs-page">
    <div class="page-header">
      <div>
        <h2>{{ t('systemLogs.title') }}</h2>
        <p class="page-caption">{{ t('ops.logHelp') }}</p>
      </div>
      <el-button type="primary" :icon="Refresh" :loading="loading" @click="loadLogs">{{ t('common.refresh') }}</el-button>
    </div>
    <el-card shadow="never" v-loading="loading">
      <el-result v-if="error" icon="warning" :title="error">
        <template #extra><el-button @click="loadLogs">{{ t('ops.retry') }}</el-button></template>
      </el-result>
      <template v-else>
        <div class="toolbar">
          <el-input v-model.trim="query" :prefix-icon="Search" clearable :placeholder="t('ops.logSearch')" :aria-label="t('ops.logSearch')" />
          <span class="dim">{{ t('pagination.total',{total:shown.length}) }} · {{ size(bytes) }}</span>
        </div>
        <el-empty v-if="!loading && !shown.length" :description="t(query?'ops.noMatch':'systemLogs.empty')" />
        <template v-else-if="compact">
          <article v-for="log in shown" :key="log.name">
            <div><strong>{{ log.name }}</strong><small>{{ size(log.size_bytes) }} · {{ formatTime(log.modified_at,locale) }}</small></div>
            <el-button type="primary" link :loading="downloading===log.name" :disabled="!!downloading" :icon="Download" @click="download(log)">
              {{ t('systemLogs.download') }}
            </el-button>
          </article>
        </template>
        <el-table v-else :data="shown" :default-sort="{prop:'modified_at',order:'descending'}" :max-height="600">
          <el-table-column prop="name" sortable :label="t('systemLogs.name')" min-width="210"/>
          <el-table-column prop="size_bytes" :label="t('systemLogs.size')" width="152" sortable>
            <template #default="{row}">{{ size(row.size_bytes) }}</template>
          </el-table-column>
          <el-table-column prop="modified_at" :label="t('systemLogs.modifiedAt')" width="185" sortable>
            <template #default="{row}">{{ formatTime(row.modified_at,locale) }}</template>
          </el-table-column>
          <el-table-column :label="t('common.operation')" width="120">
            <template #default="{row}">
              <el-button link type="primary" :loading="downloading===row.name" :disabled="!!downloading" :icon="Download" @click="download(row)">
                {{ t('systemLogs.download') }}
              </el-button>
            </template>
          </el-table-column>
        </el-table>
      </template>
    </el-card>
  </div>
</template>

<script setup>
import { onMounted, ref, computed } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessage } from 'element-plus'
import { Download, Refresh, Search } from '@element-plus/icons-vue'
import { downloadSystemLog, getSystemLogs } from '../api/system.js'
import { formatTime } from '../utils/deviceStatus.js'
import { useCompact } from '../composables/useCompact.js'

const { t,locale } = useI18n()
const compact = useCompact(975)
const logs=ref([]), downloading=ref(''), loading=ref(false), query=ref(''), error=ref('')
const shown=computed(()=>logs.value.filter(row=>row.name.toLowerCase().includes(query.value.toLowerCase())))
const bytes=computed(()=>shown.value.reduce((sum,row)=>sum+(row.size_bytes||0),0))
function size(n) {
  if (!Number.isFinite(n) || n<0) return '—'
  const units=['B','KiB','MiB','GiB','TiB']
  let unit=0
  while(n>=1024 && unit<units.length-1) { n/=1024; unit++ }
  return n.toLocaleString(locale.value,{maximumFractionDigits:1})+' '+units[unit]
}
async function loadLogs() {
  if(loading.value) return
  loading.value=true
  error.value=''
  try {
    const data=await getSystemLogs()
    logs.value=data.items.slice().sort((a,b)=>Date.parse(b.modified_at)-Date.parse(a.modified_at))
  } catch(e) {
    error.value=e.status===403 ? t('ops.superOnly') : t('systemLogs.loadFailed')
  } finally {loading.value=false}
}
async function download(log) {
  if(downloading.value) return
  downloading.value=log.name
  try {
    const {blob,filename}=await downloadSystemLog(log.name)
    const link=document.createElement('a')
    link.href=URL.createObjectURL(blob)
    link.download=filename||log.name
    link.click()
    setTimeout(()=>URL.revokeObjectURL(link.href),1000)
  } catch(e) {ElMessage.error(t('systemLogs.downloadFailed')+' · '+e.message)}
  finally {downloading.value=''}
}
onMounted(loadLogs)
</script>
<style scoped>
.toolbar,article { display:flex; align-items:center; justify-content:space-between; flex-wrap:wrap; gap:10px }
.toolbar { margin-bottom:16px }
.toolbar .el-input { width:min(100%,320px) }
article { padding:14px 0; border-top:1px solid var(--line) }
article div { flex:1; min-width:160px; overflow-wrap:anywhere }
article small { display:block; margin-top:4px; color:var(--muted) }
</style>
