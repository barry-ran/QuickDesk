<template>
  <div class="home-page ops-page">
    <div class="page-header">
      <div>
        <h2>{{ t('nav.dashboard') }}</h2>
        <p class="page-caption">{{ updateTime ? t('ops.refreshAt',{time: updateTime.toLocaleTimeString(locale,{hour12:false})}) : t('common.loading') }} · {{ t('ops.dayBoundary') }}</p>
      </div>
      <div class="ops-actions">
        <el-switch v-model="auto" :active-text="t('ops.autoRefresh')" />
        <el-button type="primary" :icon="Refresh" :loading="pending" @click="refreshAll">{{ t('common.refresh') }}</el-button>
      </div>
    </div>
    <el-alert v-if="failure" :title="failure" type="warning" show-icon :closable="false" />
    <section class="kpi-grid">
      <router-link v-for="metric in cards" :key="metric.label" :to="metric.to" class="kpi" :class="metric.color">
        <div class="kpi-name"><el-icon><component :is="metric.icon"/></el-icon>{{ metric.label }}<el-icon class="go"><ArrowRight/></el-icon></div>
        <b>{{ count(metric.value) }}</b>
        <span>{{ metric.note }}</span>
      </router-link>
    </section>
    <div class="monitor-panels">
      <TrendChart ref="trends"/>
      <ApiHealth :window-data="connections?.api_window" :available="!!connections" />
    </div>
    <section class="instance">
      <div class="instance-label"><el-icon><Connection/></el-icon>{{ t('ops.sockets') }}
        <el-tooltip :content="t('ops.socketHelp')" placement="top" :persistent="false">
          <el-icon tabindex="0" :aria-label="t('ops.socketHelp')"><InfoFilled/></el-icon>
        </el-tooltip>
      </div>
      <div v-for="[key,label] in channels" :key="key">{{ t(label) }} <b>{{ count(connections?.[key]) }}</b></div>
      <InstanceDetails/>
    </section>
    <ActivityLog ref="activity" :today="connections?.today_connections"/>
  </div>
</template>

<script setup>
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { Monitor, CircleCheck, Warning, User, Refresh, Connection, ArrowRight, InfoFilled } from '@element-plus/icons-vue'
import {getStats,getConnectionStatus} from '../api/stats.js'
import InstanceDetails from '../components/InstanceDetails.vue'
import ApiHealth from '../components/ApiHealth.vue'
import TrendChart from '../components/TrendChart.vue'
import ActivityLog from '../components/ActivityLog.vue'

const { t, locale } = useI18n()
const auto=ref(true), pending=ref(false), updateTime=ref(null)
const stats=ref(null), connections=ref(null), trends=ref(), activity=ref()
const channels=[['signal_hosts','ops.signalHosts'],['signal_clients','ops.signalClients'],['event_streams','ops.eventStreams'],['websocket_connections','ops.socketTotal']]
const failure = computed(()=>!updateTime.value ? '' : !stats.value && !connections.value ? t('ops.statsError') :
  !stats.value ? t('ops.noStatusService') : !connections.value ? t('ops.apiError') : '')
function count(value) { return Number.isFinite(value)? value.toLocaleString(locale.value):'—' }
const cards=computed(()=>{
  const data=stats.value
  const online=data?.devices_online
  const total=data?.devices_total
  const offline=Number.isFinite(online) && Number.isFinite(total) ? Math.max(0,total-online) : null
  return [
    {label:t('dashboard.totalDevices'), value:total, icon:Monitor, color:'blue', to:'/devices',
     note:t('ops.newToday',{n:count(data?.devices_new_today)})},
    {label:t('ops.onlineDevices'), value:online, icon:CircleCheck, color:'green', to:'/devices?online=true',
     note:t('ops.onlineRate',{rate:total && Number.isFinite(online) ? (online/total).toLocaleString(locale.value,{style:'percent',maximumFractionDigits:1}) : '—'})},
    {label:t('ops.offlineDevices'), value:offline, icon:Warning, color:'amber', to:'/devices?online=false',
     note:t('ops.diagnose')},
    {label:t('ops.users'), value:data?.users_total, icon:User, color:'purple', to:'/users',
     note:t('ops.activeUsers',{n:count(data?.today_active_users)})}
  ]
})
let alive=true
let timer
async function refresh() {
  if(pending.value || !alive) return
  pending.value=true
  try {
    const [devices,sockets]=await Promise.allSettled([getStats(),getConnectionStatus()])
    if(!alive) return
    stats.value=devices.status==='fulfilled' ? devices.value : null
    connections.value=sockets.status==='fulfilled' ? sockets.value : null
    updateTime.value=new Date()
  } finally {
    pending.value=false
  }
}
function refreshAll() {
  refresh()
  trends.value?.reload()
  activity.value?.reload()
}
function poll() {
  if(auto.value && !document.hidden) refresh()
}
onMounted(()=>{
  refresh()
  timer=setInterval(poll,15000)
  document.addEventListener('visibilitychange',poll)
})
onUnmounted(()=>{
  alive=false
  clearInterval(timer)
  document.removeEventListener('visibilitychange',poll)
})
</script>

<style scoped>
.home-page { display:grid; grid-template-columns:minmax(0,1fr); gap:18px }
.app-main .home-page .page-header { margin-bottom:0 }
.kpi-grid { display:grid; grid-template-columns:repeat(4,minmax(0,1fr)); gap:16px }
.kpi,.instance { border:1px solid var(--line); background:white; border-radius:12px }
.kpi { display:block; text-decoration:none; color:var(--ink); padding:17px 20px; transition:border-color .15s,box-shadow .15s }
.kpi:hover { border-color:#a9c4f4; box-shadow:0 4px 14px #234c8710 }
.kpi-name { display:flex; align-items:center; color:#445770; gap:9px; font-weight:500 }
.kpi-name .el-icon:first-child { width:30px; height:30px; background:var(--tint); color:var(--tone); border-radius:8px; font-size:17px; flex:none }
.kpi-name .go { margin-left:auto; color:#8796ad; font-size:13px }
.kpi.blue { --tone:#2363d7; --tint:#ebf2ff }
.kpi.green { --tone:#108363; --tint:#e2f7f0 }
.kpi.amber { --tone:#ab5a05; --tint:#fff2dc }
.kpi.purple { --tone:#7656c0; --tint:#f1edff }
.kpi b { font-size:30px; font-weight:650; display:block; font-variant-numeric:tabular-nums; margin:5px 0 2px; line-height:1.3; overflow-wrap:anywhere }
.kpi span { color:var(--muted); font-size:13px }
.monitor-panels { display:grid; gap:16px; grid-template-columns:minmax(0,1.55fr) minmax(345px,1fr) }
.instance,.instance-label { display:flex; align-items:center; flex-wrap:wrap }
.instance { padding:15px 20px; color:#51637c; justify-content:space-between; font-size:13px; gap:12px }
.instance-label { font-weight:600; gap:7px; color:var(--ink) }
.instance-label .el-icon:first-child { color:var(--accent); font-size:17px }
.instance-label .el-icon:last-child { color:var(--muted); cursor:help }
.instance b { margin-left:8px; font-size:15px; color:var(--ink); font-variant-numeric:tabular-nums }
@media(max-width:1140px) {
  .kpi-grid { gap:10px }
  .kpi { padding:14px }
  .monitor-panels { grid-template-columns:minmax(0,1fr) }
}
@media(max-width:1000px) { .kpi-grid { grid-template-columns:repeat(2,minmax(0,1fr)) } }
@media(max-width:640px) {
  .home-page { gap:12px }
  .kpi b { font-size:25px }
  .kpi-name,.kpi span { font-size:12px }
  .kpi-name .go { display:none }
  .kpi-name .el-icon:first-child { width:24px; height:24px }
  .instance { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); padding:12px }
  .instance-label { grid-column:1/-1 }
}
</style>
