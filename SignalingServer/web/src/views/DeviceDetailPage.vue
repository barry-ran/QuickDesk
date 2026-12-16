<template>
  <div class="device-detail-page" v-loading="loading">
    <header class="page-header">
      <div class="heading">
        <el-button :icon="ArrowLeft" @click="back">{{ t('common.back') }}</el-button>
        <h2>{{ device?.device_name || t('devices.detail') }}</h2>
      </div>
      <div class="ops-actions" v-if="device">
        <el-button :icon="Refresh" :disabled="busy" @click="loadDetail">{{ t('common.refresh') }}</el-button>
        <el-dropdown trigger="click" @command="confirm">
          <el-button :disabled="busy">{{ t('ops.manageDevice') }}<el-icon class="el-icon--right"><ArrowDown/></el-icon></el-button>
          <template #dropdown>
            <el-dropdown-menu>
              <el-dropdown-item command="unbind" :disabled="!device.user_id" :icon="Remove">{{ t('devices.forceUnbind') }}</el-dropdown-item>
              <el-dropdown-item command="rotate" :icon="Key">{{ t('ops.rotate') }}</el-dropdown-item>
              <el-dropdown-item command="delete" divided :icon="Delete"><span class="negative">{{ t('ops.deleteDevice') }}</span></el-dropdown-item>
            </el-dropdown-menu>
          </template>
        </el-dropdown>
      </div>
    </header>

    <el-result v-if="error" icon="warning" :title="t('ops.readError')" :sub-title="error">
      <template #extra><el-button @click="loadDetail">{{ t('ops.retry') }}</el-button></template>
    </el-result>
    <template v-if="device">
      <section :class="['health',{offline:!device.online}]">
        <el-icon :size="21"><CircleCheck v-if="device.online"/><Warning v-else/></el-icon>
        <div>
          <strong>{{ device.online ? t('ops.heartbeatOk') : t(reasonKey(device.offline_reason)) }}</strong>
          <div>{{ t(diagnosis) }}</div>
        </div>
      </section>
      <el-card shadow="never" class="info-card">
        <template #header><div class="card-header"><el-icon><Monitor/></el-icon>{{ t('devices.basicInfo') }}
          <el-tag :type="device.online ? 'success' : 'info'">{{ t(stateKey(device)) }}</el-tag>
        </div></template>
        <dl>
          <div>
            <dt>{{ t('devices.deviceId') }}</dt>
            <dd>{{ device.device_id }} <el-button link :icon="CopyDocument" :aria-label="t('ops.copyId')" @click="copyId" /></dd>
          </div>
          <div><dt>{{ t('devices.os') }}</dt><dd>{{ device.os || '—' }} {{ device.os_version }}</dd></div>
          <div><dt>{{ t('devices.appVersion') }}</dt><dd>{{ device.app_version || '—' }}</dd></div>
          <div><dt>{{ t('devices.lastSeen') }}</dt><dd>{{ formatTime(device.last_seen_at || device.last_seen,locale) }}</dd></div>
          <div><dt>{{ t('devices.heartbeat') }}</dt><dd>{{ t(device.presence?.heartbeat?'ops.heartbeatPresent':'ops.heartbeatAbsent') }}</dd></div>
          <div><dt>{{ t('devices.wsCount') }}</dt><dd>{{ device.presence?.ws_count ?? '—' }}</dd></div>
          <div><dt>{{ t('devices.createdAt') }}</dt><dd>{{ formatTime(device.created_at,locale) }}</dd></div>
          <div><dt>{{ t('ops.loginFlag') }}</dt><dd>{{ t(device.logged_in_intent?'common.on':'common.off') }}</dd></div>
          <div v-if="device.access_code_set!==undefined"><dt>{{ t('ops.passcode') }}</dt><dd>{{ t(device.access_code_set?'common.enabled':'common.disabled') }}</dd></div>
          <div class="uuid"><dt>UUID</dt><dd>{{ device.device_uuid || '—' }}</dd></div>
        </dl>
      </el-card>
      <el-card shadow="never" class="info-card">
        <template #header><div class="card-header"><el-icon><User/></el-icon>{{ t('devices.boundUser') }}</div></template>
        <dl v-if="device.user_id">
          <div><dt>{{ t('userMgmt.username') }}</dt><dd><router-link :to="'/users/'+device.user_id">{{ account.username || '#'+device.user_id }}</router-link></dd></div>
          <div><dt>{{ t('userMgmt.phone') }}</dt><dd>{{ account.phone || '—' }}</dd></div>
          <div><dt>{{ t('userMgmt.email') }}</dt><dd>{{ account.email || '—' }}</dd></div>
          <div><dt>{{ t('userMgmt.level') }}</dt><dd>{{ account.level ?? '—' }}</dd></div>
        </dl>
        <span v-else class="dim">{{ t('ops.unbound') }}</span>
      </el-card>
      <el-card shadow="never" class="info-card">
        <template #header><div class="card-header"><el-icon><Clock/></el-icon>{{ t('ops.lastConnections') }}</div></template>
        <el-alert v-if="device.history_available===false" type="warning" :closable="false" :title="t('ops.historyError')"/>
        <el-empty v-else-if="!records.length" :image-size="60" :description="t('dashboard.noActivity')"/>
        <ul v-else class="events">
          <li v-for="(row,i) in records" :key="row.id ?? i">
            <el-tag :type="row.status==='success'?'success':row.status==='timeout'?'warning':'danger'">{{ t(status(row.status)) }}</el-tag>
            <time>{{ formatTime(row.created_at,locale) }}</time>
            <span>{{ row.duration>0 ? t('ops.durationSec',{n:row.duration}) : '—' }}</span>
            <span class="dim">{{ row.device_name || '—' }}</span>
            <span>{{ row.error_msg || '' }}</span>
          </li>
        </ul>
      </el-card>
    </template>
  </div>
</template>

<script setup>
import { computed, onMounted, ref } from 'vue'
import {useI18n} from 'vue-i18n'
import {useRoute,useRouter} from 'vue-router'
import {ElMessage, ElMessageBox} from 'element-plus'
import {ArrowLeft, ArrowDown, Key, Delete, Remove, User, Monitor, Clock, Refresh, Warning, CircleCheck, CopyDocument} from '@element-plus/icons-vue'
import {getDeviceDetail,deleteDevice,forceUnbindDevice,rotateDeviceSecret} from '../api/admin_device.js'
import {reasonKey, stateKey, formatTime} from '../utils/deviceStatus.js'

const {t,locale} = useI18n()
const router=useRouter()
const id=String(useRoute().params.deviceId)
const device=ref(null), account=ref({}), records=ref([])
const loading=ref(false), acting=ref(false), error=ref('')
const busy=computed(()=>loading.value||acting.value)
const diagnosis=computed(()=>{
  if(device.value?.online) return 'ops.presenceHint'
  if(device.value?.offline_reason==='heartbeat_missing') return 'ops.heartbeatHelp'
  if(device.value?.offline_reason==='ws_disconnected') return 'ops.signalHelp'
  return 'ops.offlineHelp'
})
function status(name) {
  return name==='success'?'common.success':name==='failed'?'common.failed':name==='timeout'?'ops.timeout':'common.unknown'
}
function back() {
  if (history.state?.back?.startsWith('/')) router.back()
  else router.replace('/devices')
}
async function copyId() {
  try { await navigator.clipboard.writeText(id); ElMessage.success(t('ops.copied')) }
  catch { ElMessage.info(t('ops.manualCopy')) }
}
async function loadDetail() {
  if(loading.value) return
  loading.value=true
  error.value=''
  try {
    const result=await getDeviceDetail(id)
    const item=result.device||result
    if(String(item.device_id)!==id) throw new Error(t('ops.invalidReply'))
    device.value=item
    account.value=result.user||result.boundUser||result.bound_user||{}
    records.value=result.connection_history||result.connectionHistory||[]
  } catch(e) {
    device.value=null
    error.value=e.status===503?t('ops.noStatusService'):e.message
  } finally {loading.value=false}
}
async function confirm(op) {
  if(busy.value || !device.value) return
  const actions={
    unbind:[forceUnbindDevice,'devices.forceUnbind','ops.unbindHint'],
    rotate:[rotateDeviceSecret,'ops.rotate','ops.rotateHint'],
    delete:[deleteDevice,'ops.deleteDevice','devices.deleteConfirm']
  }
  const [run,title,hint]=actions[op]
  acting.value=true
  try {
    await ElMessageBox.confirm(t(hint),t(title)+' · '+id,{
      type:'warning', confirmButtonText:t(title), cancelButtonText:t('common.cancel'),
      confirmButtonClass:op==='delete'?'el-button--danger':''
    })
    await run(id)
    ElMessage.success(t('common.success'))
    if(op==='delete') back()
    else await loadDetail()
  } catch(e) { if(e?.message) ElMessage.error(e.message) }
  finally {acting.value=false}
}
onMounted(loadDetail)
</script>

<style scoped>
.heading,.health { display:flex; align-items:center; gap:12px }
.heading { min-width:0; flex:1 }
.heading h2 { overflow:hidden; white-space:nowrap; text-overflow:ellipsis }
.health { padding:14px 17px; background:#e6f6f1; color:#066347; border-radius:10px; line-height:1.7; margin:0 0 16px; font-size:13px }
.health.offline { background:#fff4de; color:#884909 }
.health .el-icon { flex:none }
.health strong { font-size:15px }
.info-card { margin-bottom:16px }
.card-header .el-tag { margin-left:auto }
dl { display:grid; grid-template-columns:repeat(auto-fit,minmax(225px,1fr)); margin:0; gap:18px 30px }
dt { color:var(--muted); font-size:13px }
dd { margin:5px 0 0; overflow-wrap:anywhere; font-variant-numeric:tabular-nums }
dd a { color:var(--accent) }
.uuid { grid-column:span 2 }
.events { margin:0; padding:0; list-style:none }
.events li { display:grid; grid-template-columns:84px 150px 95px minmax(120px,1fr) minmax(125px,1.4fr); align-items:center; gap:12px; padding:10px 0; overflow-wrap:anywhere }
.events li + li { border-top:1px solid var(--line) }
.events .el-tag { justify-self:start }
@media(max-width:980px) {
  .events li { grid-template-columns:80px 1fr auto; gap:6px }
  .events span:nth-child(n+4) { grid-column:1/-1 }
}
@media(max-width:660px) {
  .heading { flex-basis:100% }
  dl { grid-template-columns:minmax(0,1fr); gap:12px }
  dl div { display:grid; grid-template-columns:105px minmax(0,1fr); align-items:baseline }
  .uuid { grid-column:auto }
  dd { margin:0 }
}
</style>
