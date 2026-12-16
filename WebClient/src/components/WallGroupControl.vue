<template>
  <button v-if="ids.length >= 2" type="button" data-testid="wall-group-control" @click="open">
    {{ tr('群控', 'Group control') }}
  </button>
  <dialog ref="dialog" class="group-console" aria-labelledby="wall-group-title" data-testid="wall-group-console"
          @cancel.prevent="close" @close="reset" @wheel.stop>
    <template v-if="rows.length">
      <header>
        <h2 id="wall-group-title">{{ tr('群控', 'Group control') }} · {{ rows.length }}</h2>
        <strong role="status" :class="{ running }">
          {{ running ? tr('正在同步键鼠', 'Broadcasting input') :
             phase === 'paused' ? tr('已暂停', 'Paused') :
             phase === 'changed' ? tr('已停止', 'Stopped') : tr('只读核对', 'Review only') }}
        </strong>
        <button type="button" class="exit" data-testid="wall-group-exit" @mousedown.prevent @click="close">
          {{ tr('退出群控', 'Exit group') }} · Esc
        </button>
      </header>
      <div class="body">
        <div class="monitor">
          <video v-if="source?.stream && phase !== 'changed'" :key="source.id" ref="video"
                 :srcObject.prop="source.stream" autoplay muted playsinline disablepictureinpicture
                 tabindex="-1" :aria-label="source.name" :class="{ running }"
                 @loadeddata="loaded" @playing="loaded" @error="invalidate"/>
          <span v-else>{{ tr('等待核对设备', 'Waiting for review') }}</span>
        </div>
        <aside :aria-label="tr('群控设备名单', 'Group members')">
          <div v-for="row in rows" :key="row.id" :class="{ primary: row.id === sourceId }">
            <b>{{ row.name }}</b>
            <small>{{ row.id }}<template v-if="row.stream"> · {{ row.width }} × {{ row.height }}</template></small>
            <span v-if="!row.stream" class="warning">{{ tr('会话未就绪', 'Session unavailable') }}</span>
            <span v-else-if="row.id === sourceId">{{ tr('主控', 'Source') }}</span>
            <template v-else>
              <span>{{ tr('跟随', 'Follower') }}</span>
              <button type="button" :disabled="phase === 'changed'" :aria-label="tr('设为主控', 'Make source') + ' ' + row.name"
                      @mousedown.prevent @click="choose(row.id)">{{ tr('设为主控', 'Make source') }}</button>
            </template>
          </div>
        </aside>
      </div>
      <footer>
        <p v-if="phase === 'changed'" class="warning" role="alert">
          {{ tr('会话、画面尺寸或输入通道发生变化。请重新核对名单。', 'Session, display or input channel changed. Review the group again.') }}
        </p>
        <p v-else-if="!ready" class="warning">
          {{ tr('请先在屏幕墙连接名单中的所有设备，或取消勾选未就绪的设备。', 'Connect every listed device on the wall or deselect unavailable devices.') }}
        </p>
        <p v-else-if="running">
          {{ tr('在主控画面操作会同步到所有列出的设备。离开画面焦点将暂停。', 'Input on the source goes to every listed device. Losing focus pauses control.') }}
        </p>
        <p v-else>
          {{ tr('请逐台核对。键鼠将按相对位置同步，界面不同可能点到不同内容。', 'Check every device. Relative clicks can hit different controls on different desktops.') }}
        </p>
        <button v-if="running" type="button" class="pause" data-testid="wall-group-pause" @mousedown.prevent @click="pause">
          {{ tr('暂停群控', 'Pause') }}
        </button>
        <button v-else-if="phase === 'changed' || !ready" type="button" @click="review">
          {{ tr('重新核对', 'Review again') }}
        </button>
        <button v-else type="button" class="start" data-testid="wall-group-start" :disabled="!hasVideo" @click="begin">
          {{ phase === 'paused' ? tr('确认恢复', 'Confirm resume') : tr('确认开始群控', 'Confirm start') }} · {{ rows.length }}
        </button>
      </footer>
    </template>
  </dialog>
</template>

<script setup>
import { computed, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { matchesReview, reviewMember, startGroupInput } from '../utils/wallGroupInput.js'

const props = defineProps({
  ids: { type: Array, required: true },
  catalog: { type: Map, required: true },
  sessions: { type: Object, required: true },
  scope: { type: String, required: true },
  groupId: { type: [Number, String], required: true },
  focusId: { type: String, default: '' },
})
const emit = defineEmits(['pause-rotation'])
const { locale } = useI18n()
const tr = (zh, en) => locale.value.startsWith('zh') ? zh : en
const dialog = ref(null)
const video = ref(null)
const rows = shallowRef([])
const sourceId = ref('')
const phase = ref('review')
const hasVideo = ref(false)
const running = computed(() => phase.value === 'running')
const source = computed(() => rows.value.find(row => row.id === sourceId.value))
const ready = computed(() => rows.value.length >= 2 && rows.value.every(row => row.stream))
const endpoint = id => props.sessions.endpoint(id)
let input, timer

function loaded(event) {
  const el = event.target
  hasVideo.value = el === video.value && source.value?.stream === el.srcObject &&
    el.readyState >= 2 && el.videoWidth > 0 && el.videoHeight > 0
}
let request = 0
function pause() {
  request++
  input?.stop()
  if (phase.value === 'authorizing') props.sessions.releaseControl?.(rows.value.map(row => row.id))
}
function invalidate() {
  pause()
  phase.value = 'changed'
  hasVideo.value = false
}
function reset() {
  clearInterval(timer)
  pause()
  if (rows.value.length) props.sessions.setControlTargets?.([], '')
  rows.value = []
  sourceId.value = ''
  hasVideo.value = false
}
function close() {
  reset()
  dialog.value?.close()
}
function review() {
  pause()
  phase.value = 'review'
  hasVideo.value = false
  rows.value = props.ids.map(id => ({
    id, name: props.catalog.get(id)?.name || id, ...reviewMember(id, endpoint),
  }))
  sourceId.value = rows.value.find(row => row.stream)?.id || ''
  props.sessions.setControlTargets?.([...props.ids], sourceId.value)
  if (video.value) loaded({ target: video.value })
}
function open() {
  if (!props.scope || props.focusId || props.ids.length < 2 || dialog.value.open) return
  emit('pause-rotation')
  review()
  dialog.value.showModal()
  // Track mute, session replacement and geometry can change without a DOM
  // event. Every input dispatch independently rechecks the original targets.
  timer = setInterval(() => {
    if (input) input.audit()
    else if (ready.value && phase.value !== 'changed' && !matchesReview(rows.value, endpoint)) invalidate()
  }, 250)
}
function choose(id) {
  pause()
  hasVideo.value = false
  sourceId.value = id
  props.sessions.setControlTargets?.([...props.ids], id)
}
async function begin() {
  if (input || !dialog.value.open || !hasVideo.value || !video.value || phase.value === 'changed') return
  if (!matchesReview(rows.value, endpoint)) return invalidate()
  const ids = rows.value.map(row => row.id)
  if (props.sessions.acquireControl) {
    if (phase.value === 'authorizing') return
    phase.value = 'authorizing'
    const attempt = ++request
    const authorized = await props.sessions.acquireControl(ids)
    if (request !== attempt) return
    if (!authorized || !dialog.value.open || !matchesReview(rows.value, endpoint)) return invalidate()
  }
  video.value.focus({ preventScroll: true })
  input = startGroupInput(video.value, rows.value, sourceId.value, endpoint, reason => {
    input = null
    props.sessions.releaseControl?.(ids)
    phase.value = reason === 'changed' ? 'changed' : 'paused'
    if (reason === 'exit') close()
  })
  if (input) phase.value = 'running'
}
watch(() => [props.scope, props.groupId, props.focusId, JSON.stringify(props.ids)], () => {
  if (rows.value.length) close()
}, { flush: 'sync' })
watch(() => ready.value && !matchesReview(rows.value, endpoint), changed => {
  if (changed) invalidate()
}, { flush: 'sync' })
onBeforeUnmount(close)
</script>

<style scoped>
.group-console {
  width: min(1140px, 96vw); height: min(760px, 94dvh); margin: auto; padding: 14px; box-sizing: border-box;
  border: 1px solid var(--line); border-radius: 12px; background: #172238; color: #eff4ff; font-size: 13px;
}
.group-console[open] { display: grid; grid-template-rows: auto minmax(0, 1fr) auto; gap: 12px; }
.group-console::backdrop { background: #060a15c9; }
header, footer { display: flex; gap: 12px; align-items: center; }
h2 { font-size: 16px; margin: 0; }
strong { color: #a3d0ff; }
strong.running, .warning { color: #ffd49b; }
button {
  cursor: pointer; background: #25324b; color: #eff4ff; border: 1px solid var(--line); border-radius: 6px;
  padding: 6px 10px; font-size: inherit; white-space: nowrap;
}
button:hover:enabled { filter: brightness(1.2); }
button:disabled { cursor: default; opacity: .55; }
.exit { margin-left: auto; color: #ffbfba; }
.body { display: grid; grid-template-columns: minmax(0, 1fr) clamp(190px, 24vw, 270px); gap: 10px; min-height: 0; }
.monitor {
  display: grid; grid-template: minmax(0, 1fr) / minmax(0, 1fr); place-items: center;
  min-height: 0; overflow: hidden; background: #080c15; border-radius: 8px;
}
video { width: 100%; height: 100%; min-height: 0; min-width: 0; object-fit: contain; }
video.running { outline: 2px solid #ffbb65; outline-offset: -2px; }
aside { overflow: auto; }
aside div { padding: 10px; border-bottom: 1px solid var(--line); color: var(--muted); line-height: 24px; }
aside div.primary { background: #224267; color: #d9edff; border-radius: 6px; }
aside b, aside small { display: block; overflow-wrap: anywhere; line-height: 1.5; }
aside b { color: #eff4ff; }
aside button { font-size: 12px; margin-left: 10px; padding: 3px 6px; }
p { margin: 0; flex: 1; color: var(--muted); }
.pause { color: #182030; background: #ffc779; }
.start { background: #1266bb; }
@media (max-width: 630px) {
  .body { grid-template-columns: 1fr; grid-template-rows: minmax(0, 1fr) 30%; }
  header, footer { flex-wrap: wrap; gap: 6px; }
}
</style>
