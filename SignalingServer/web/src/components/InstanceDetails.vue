<template>
  <el-button type="primary" link @click="open=true">{{ t('ops.resources') }}<el-icon><ArrowRight/></el-icon></el-button>
  <el-dialog v-model="open" width="530px" :title="t('ops.resources')" append-to-body @open="load" @closed="seq++">
    <div class="resource-summary" v-loading="loading">
      <p>{{ t('ops.resourceScope') }}</p>
      <dl v-if="system">
        <div><dt>{{ t('ops.uptime') }}</dt><dd>{{ uptime }}</dd></div>
        <div><dt>CPU</dt><dd>{{ percent(system.cpu_percent) }}</dd></div>
        <div><dt>{{ t('ops.memory') }}</dt><dd>{{ bytes(system.mem_used) }} / {{ bytes(system.mem_total) }}</dd></div>
        <div><dt>{{ t('ops.runtime') }}</dt><dd>{{ system.go_version || '—' }} · {{ system.num_goroutines ?? '—' }} goroutines</dd></div>
      </dl>
      <el-alert v-else-if="!loading" :closable="false" type="warning" :title="t('ops.systemUnavailable')" />
      <h3>{{ t('ops.recordStorage') }}</h3>
      <dl v-if="storage">
        <div><dt>{{ t('ops.mediaUsage') }}</dt><dd>{{ bytes(storage.total_bytes) }} · {{ t('ops.files',{n:storage.artifact_count}) }}</dd></div>
        <div><dt>{{ t('ops.retention') }}</dt><dd>{{ storage.retention_days ? t('ops.days',{n:storage.retention_days}) : t('ops.noPurge') }}</dd></div>
      </dl>
      <el-alert v-else-if="!loading" :closable="false" type="info" :title="t('ops.storageUnavailable')" />
    </div>
    <template #footer>
      <el-button :icon="Refresh" :loading="loading" @click="load">{{ t('common.refresh') }}</el-button>
      <el-button type="primary" @click="open=false">{{ t('ops.close') }}</el-button>
    </template>
  </el-dialog>
</template>
<script setup>
import {computed,ref,onBeforeUnmount} from 'vue'
import {ArrowRight,Refresh} from '@element-plus/icons-vue'
import {useI18n} from 'vue-i18n'
import {getSystemStatus,getRecordingUsage} from '../api/stats.js'

const {t,locale}=useI18n()
const system=ref(null),storage=ref(null),open=ref(false),loading=ref(false)
let seq=0
function percent(v) {
  return Number.isFinite(v) ? v.toLocaleString(locale.value,{maximumFractionDigits:1})+'%' : '—'
}
function bytes(n) {
  if (!Number.isFinite(n)) return '—'
  const units=['B','KiB','MiB','GiB','TiB']
  let index=0
  while(n>=1024 && index<units.length-1) { n/=1024; index++ }
  return n.toLocaleString(locale.value,{maximumFractionDigits:1})+' '+units[index]
}
const uptime=computed(()=>{
  const s=system.value?.uptime_seconds
  if (!Number.isFinite(s)) return '—'
  return t('ops.uptimeValue',{d:Math.floor(s/86400),h:Math.floor(s/3600)%24,m:Math.floor(s/60)%60})
})
async function load() {
  const request=++seq
  loading.value=true
  const [host,media]=await Promise.allSettled([getSystemStatus(),getRecordingUsage()])
  if(request!==seq) return
  system.value=Number.isFinite(host.value?.uptime_seconds) ? host.value : null
  storage.value=Number.isFinite(media.value?.artifact_count) ? media.value : null
  loading.value=false
}
onBeforeUnmount(()=>{seq++})
</script>
<style scoped>
.resource-summary { min-height:230px }
.resource-summary p { margin:0 0 12px; color:var(--muted) }
.resource-summary h3 { margin:22px 0 8px; color:var(--ink); font-size:15px }
.resource-summary dl { margin:0 }
.resource-summary dl div { display:flex; justify-content:space-between; align-items:baseline; border-bottom:1px solid var(--line); padding:11px 0; gap:12px }
.resource-summary dd { margin:0; color:var(--ink); font-variant-numeric:tabular-nums; text-align:right }
</style>
