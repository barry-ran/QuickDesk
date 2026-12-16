<template>
  <el-card shadow="never" class="api-panel" data-testid="api-health">
    <template #header>
      <div class="card-header">
        <strong>{{ t('ops.apiHealth') }}</strong>
        <small>{{ t('ops.fiveMinutes') }}</small>
        <el-button type="primary" link :disabled="!endpoints.length" @click="open=true">{{ t('ops.apiDetail') }} <el-icon><ArrowRight/></el-icon></el-button>
      </div>
    </template>
    <div v-if="!windowData" class="no-window">{{ t(available?'ops.legacyApi':'ops.apiError') }}</div>
    <template v-else>
      <div class="rps">
        <div><span>{{ t('ops.throughput') }}</span><strong>{{ number(windowData.rps) }} <small>req/s</small></strong></div>
        <div class="bars" :aria-label="t('ops.buckets')" role="img">
          <el-tooltip v-for="(point,index) in windowData.trend" :key="index" :content="t('ops.bucket',{n:point.requests,e:point.server_errors})">
            <div class="bar-zone" :class="{skipped:(10-index-1)*30>=windowData.observed_seconds}">
              <i :class="{fault:point.server_errors>0}" :style="{height: Math.max(3, point.requests*100/maxRequests)+'%'}"></i>
            </div>
          </el-tooltip>
        </div>
      </div>
      <div class="api-numbers">
        <div><span>{{ t('ops.serverFailures') }}</span>
          <b :class="{negative:windowData.server_errors}">{{ number(windowData.server_errors) }}
            <small>{{ windowData.requests ? number(windowData.server_error_rate)+'%' : '—' }}</small>
          </b>
        </div>
        <div><span>{{ t('ops.clientErrors') }}</span><b>{{ number(windowData.client_errors) }}</b></div>
        <div><span>{{ t('ops.latency') }}</span><b>{{ windowData.requests ? number(windowData.avg_ms)+' ms' : '—' }}</b></div>
        <div><span>{{ t('ops.slow',{n:windowData.slow_threshold_ms/1000}) }}</span><b>{{ number(windowData.slow_requests) }}</b></div>
      </div>
      <p>{{ windowData.observed_seconds < windowData.window_seconds ? t('ops.warming',{n:windowData.observed_seconds}) : t('ops.apiHint') }}</p>
    </template>
    <el-dialog v-model="open" :title="t('ops.apiDetail')+' · '+t('ops.fiveMinutes')" width="1080px" append-to-body>
      <p class="api-help">{{ t('ops.apiHelp') }}</p>
      <el-table :data="endpoints" max-height="420" :default-sort="{prop:'server_errors',order:'descending'}">
        <el-table-column prop="path" :label="t('ops.endpoint')" min-width="326" show-overflow-tooltip>
          <template #default="{row}"><div class="method">{{ row.method }}</div><code>{{ row.path }}</code></template>
        </el-table-column>
        <el-table-column v-for="[key,label] in measures" :key="key" :label="t(label)" :prop="key" sortable min-width="101" align="right">
          <template #default="{row}"><span :class="{negative:key==='server_errors'&&row[key]}">{{ number(row[key]) }}</span></template>
        </el-table-column>
      </el-table>
    </el-dialog>
  </el-card>
</template>

<script setup>
import { ref,computed } from 'vue'
import {useI18n} from 'vue-i18n'
import {ArrowRight} from '@element-plus/icons-vue'
const props=defineProps({windowData:Object,available:Boolean})
const {t,locale}=useI18n()
const open=ref(false)
const measures=[['requests','ops.requests'],['server_errors','ops.serverCode'],['client_errors','ops.clientCode'],
  ['slow_requests','ops.slowCount'],['avg_ms','ops.avgMs'],['max_ms','ops.maxMs']]
const endpoints=computed(()=>[...(props.windowData?.endpoints||[])].sort((a,b)=>b.server_errors-a.server_errors || b.slow_requests-a.slow_requests || b.requests-a.requests))
const maxRequests=computed(()=>Math.max(1,...(props.windowData?.trend||[]).map(b=>b.requests)))
const number=value=>Number.isFinite(value)?value.toLocaleString(locale.value,{maximumFractionDigits:2}):'—'
</script>
<style scoped>
.card-header small { color:var(--muted); font-size:12px; font-weight:400 }
.card-header .el-button { margin-left:auto; font-size:13px }
.rps { display:flex; justify-content:space-between; align-items:center; gap:16px; padding-bottom:13px; border-bottom:1px solid var(--line) }
.rps span,.api-numbers span,.api-help { font-size:13px; color:var(--muted) }
.rps strong { font-size:25px; display:block; font-variant-numeric:tabular-nums }
.rps small,.api-numbers small { font-size:13px; font-weight:500; color:var(--muted); margin-left:4px }
.bars { display:flex; gap:4px; height:45px; width:46%; align-self:flex-end }
.bar-zone { display:flex; align-items:flex-end; flex:1; height:100% }
.bars i { display:block; width:100%; background:#6599ef; border-radius:3px 3px 0 0 }
.bars .skipped i { background:#cbd5e1 }
.bars .fault { background:#dd6860 }
.api-numbers { display:grid; grid-template-columns:repeat(2,1fr); gap:10px 20px; margin:13px 0 }
.api-numbers b { display:block; font-size:19px; font-variant-numeric:tabular-nums }
.api-panel p { color:var(--muted); font-size:12px; margin:8px 0 0 }
.api-help { margin:0 0 14px }
.no-window { min-height:200px; display:grid; place-content:center; color:var(--muted) }
code { white-space:nowrap; font-size:12px }
.method { color:#435a7d; font-size:12px; font-weight:600 }
</style>
