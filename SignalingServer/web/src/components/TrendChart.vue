<template>
  <el-card shadow="never" class="trend-panel">
    <template #header>
      <div class="card-header">
        <strong>{{ t('ops.activityTrend') }} <small class="dim">UTC</small></strong>
        <el-radio-group v-model="range" size="small" :aria-label="t('ops.activityTrend')" @change="reload">
          <el-radio-button v-for="span in ['24h','7d','30d']" :key="span" :value="span">{{ span }}</el-radio-button>
        </el-radio-group>
      </div>
    </template>
    <div v-if="error" class="chart-message">{{ t('ops.trendError') }}<el-button link type="primary" @click="reload">{{ t('ops.retry') }}</el-button></div>
    <div ref="canvas" v-show="!error" v-loading="pending" class="trend" role="img" :aria-label="t('ops.activityTrend')"/>
  </el-card>
</template>

<script setup>
import { nextTick, ref, onMounted, onUnmounted, watch } from 'vue'
import {useI18n} from 'vue-i18n'
import {init, use} from 'echarts/core'
import { LineChart } from 'echarts/charts'
import { GridComponent, LegendComponent, TooltipComponent } from 'echarts/components'
import { CanvasRenderer } from 'echarts/renderers'
import {getTrends} from '../api/stats.js'

use([LineChart,GridComponent,LegendComponent,TooltipComponent,CanvasRenderer])
const {t,locale}=useI18n()
const range=ref('24h'), canvas=ref(null), pending=ref(false), error=ref(false)
let chart, data, seq=0
const observer=new ResizeObserver(()=>chart?.resize())
function draw() {
  if(!data || !canvas.value || error.value) return
  if(!chart) chart=init(canvas.value)
  const columns=[['connections','ops.reports'],['devices','ops.newDevices'],['users','ops.newUsers']]
  const times=Array.from(new Set(columns.flatMap(([key])=>(data[key]||[]).map(p=>p.day)))).sort()
  const hourly=data.interval==='hour' || (range.value==='24h' && times.length>2)
  const labels=times.map(value=>hourly ? value.slice(11,16) : value.slice(5,10))
  chart.setOption({
    animationDuration:250,
    textStyle:{fontFamily:'Segoe UI, Microsoft YaHei UI, sans-serif'},
    color:['#2a69de','#119376','#9266cf'],
    tooltip:{trigger:'axis',renderMode:'richText',confine:true,
      formatter:items=>[times[items[0]?.dataIndex]?.slice(0,hourly?16:10).replace('T',' ')+' UTC',
        ...items.map(item=>item.seriesName+'  '+item.value)].join('\n')},
    legend:{top:0,left:0,itemWidth:18,itemGap:16,textStyle:{color:'#526480'}},
    grid:{top:53,left:12,right:26,bottom:12,containLabel:true},
    xAxis:{type:'category',data:labels,boundaryGap:false,axisTick:{show:false},axisLine:{lineStyle:{color:'#e1e7ef'}},
      axisLabel:{color:'#70829a',hideOverlap:true,margin:12}},
    yAxis:{type:'value',minInterval:1,axisLabel:{color:'#70829a'},splitLine:{lineStyle:{color:'#e7edf5',type:'dashed'}}},
    series:columns.map(([key,label],index)=>{
      const counts=new Map((data[key]||[]).map(p=>[p.day,p.count]))
      return {type:'line',name:t(label),data:times.map(k=>counts.get(k)??0),symbol:'circle',symbolSize:6,
        showSymbol:times.length<=7,lineStyle:{width:2},areaStyle:index===0?{opacity:.07}:undefined}
    })
  },true)
}
async function reload() {
  const request=++seq
  pending.value=true
  try {
    const result=await getTrends(range.value)
    if(request!==seq) return
    if(!Array.isArray(result?.connections)) throw new Error()
    data=result
    error.value=false
    await nextTick()
    draw()
  } catch {
    if(request===seq) error.value=true
  } finally {
    if(request===seq) pending.value=false
  }
}
watch(locale,draw)
onMounted(()=>{observer.observe(canvas.value);reload()})
onUnmounted(()=>{seq++;observer.disconnect();chart?.dispose()})
defineExpose({reload})
</script>
<style scoped>
.card-header { justify-content:space-between }
.trend,.chart-message { height:244px; width:100% }
.chart-message { display:grid; place-content:center; color:var(--muted); gap:12px }
</style>
