<template>
  <button class="quality" type="button" :title="labels.title" :aria-label="labels.title" @click="panel.showModal()">
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 20v-4h2v4zM8 20v-8h2v8zM13 20V8h2v12zM18 20V4h2v16z"/></svg>
  </button>
  <dialog ref="panel" aria-labelledby="wall-quality-title" @click.self="panel.close()">
    <form method="dialog">
      <h3 id="wall-quality-title">{{ labels.title }}</h3>
      <div class="presets">
        <button v-for="(preset, name) in presets" :key="name" type="button"
                :aria-pressed="sessions.quality.fps === preset.fps && sessions.quality.mbps === preset.mbps"
                @click="Object.assign(sessions.quality, preset)">{{ labels[name] }}</button>
      </div>
      <label>{{ labels.rate }}
        <select v-model.number="sessions.quality.fps">
          <option :value="0">{{ labels.auto }}</option>
          <option v-for="fps in [2,5,10,15,30]" :key="fps" :value="fps">{{ fps }} fps</option>
        </select>
      </label>
      <label>{{ labels.budget }}
        <select v-model.number="sessions.quality.mbps">
          <option :value="0">{{ labels.unlimited }}</option>
          <option v-for="n in [2,5,10,20,50]" :key="n" :value="n">{{ n }} Mbps</option>
        </select>
      </label>
      <label v-if="sessions.quality.mbps">{{ labels.adaptive }} · {{ sessions.quality.budget.toFixed(1) }} Mbps
        <input type="checkbox" v-model="sessions.quality.adaptive"/>
      </label>
      <p>{{ labels.traffic }} {{ sessions.quality.measured < 0 ? '—' : sessions.quality.measured.toFixed(2) }} Mbps</p>
      <small>{{ labels.info }}</small>
      <button>{{ labels.done }}</button>
    </form>
  </dialog>
</template>

<script setup>
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { presets } from '../utils/wallQuality.js'
defineProps({ sessions: { type: Object, required: true } })
const { locale } = useI18n()
const panel = ref(null)
const labels = computed(() => locale.value.startsWith('zh') ? {
  economy: '节流', balanced: '均衡', detail: '清晰', adaptive: '动态预算',
  title: '预览画质', rate: '预览帧率', auto: '自动', budget: '整墙带宽目标', unlimited: '不限',
  traffic: '当前视频流量', info: '自动模式优先保障主画面。带宽为协商目标，实际用量可能波动。', done: '完成',
} : {
  economy: 'Economy', balanced: 'Balanced', detail: 'Detail', adaptive: 'Adaptive budget',
  title: 'Preview quality', rate: 'Frame rate', auto: 'Automatic', budget: 'Wall bandwidth target', unlimited: 'Unlimited',
  traffic: 'Video traffic', info: 'Automatic mode prioritizes the main view. Bandwidth is a negotiated target and may vary.', done: 'Done',
})
</script>

<style scoped>
.presets { display: flex; flex-wrap: wrap; gap: 8px; }
.presets button[aria-pressed=true] { border-color: #69b1ff; color: #a8d4ff; }
button, select { font: inherit; border: 1px solid var(--border); background: var(--bg-card); color: var(--text-primary); border-radius: 6px; min-height: 34px; padding: 5px 9px; cursor: pointer; }
button:hover { background: var(--bg-input); }
.quality { display: grid; place-items: center; }
svg { width: 16px; height: 16px; stroke: currentColor; fill: currentColor; }
dialog { margin: auto; color: var(--text-primary); background: var(--bg-card); width: min(92vw, 400px); border: 1px solid var(--border); border-radius: 12px; }
dialog::backdrop { background: #060a15af; }
form { padding: 20px; display: grid; gap: 14px; }
label { display: flex; justify-content: space-between; align-items: center; flex-wrap: wrap; gap: 6px; }
small { color: #b4c1d5; }
</style>
