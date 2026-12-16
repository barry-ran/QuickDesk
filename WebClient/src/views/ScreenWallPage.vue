<template>
  <section ref="root" class="screen-wall" :aria-label="t('wall.title')">
    <div v-if="!scope" class="wall-empty">
      <h2>{{ t('wall.title') }}</h2>
      <p>{{ t(stale ? 'wall.reload' : auth.isLoggedIn ? 'wall.pending' : 'wall.login') }}</p>
      <button v-if="!auth.isLoggedIn && !stale" class="primary" @click="login()">{{ t('user.login') }}</button>
    </div>
    <template v-else>
      <header v-if="!focus" class="wall-bar">
        <select class="groups" :value="work.active" :aria-label="t('wall.groupChoice')" :title="t('wall.switchWarning')"
                @change="changeGroup(Number($event.target.value))">
          <option v-for="(g, index) in work.groups" :key="index" :value="index">{{ g.name || t('wall.default') }}</option>
        </select>
        <button @click="show('manage')">{{ t('wall.manage') }}</button>
        <button v-if="members.length" class="symbol" :title="t('wall.find')" :aria-label="t('wall.find')" @click="show('find')">
          <svg viewBox="0 0 24 24"><circle cx="10" cy="10" r="7"/><path d="M15 15l6 6"/></svg>
        </button>
        <span class="space"></span>
        <select data-testid="wall-grid" :value="size" :aria-label="t('wall.grid')" @change="setGrid(Number($event.target.value))">
          <option value="4">2 × 2</option><option value="6">3 × 2</option><option value="9">3 × 3</option>
        </select>
        <button v-if="members.length" data-testid="wall-add" @click="show('add')">＋ {{ t('wall.add') }}</button>
        <button v-if="targets.length" data-testid="wall-start" class="primary" :title="t('wall.capacity')" @click="requestBatch(targets)">
          {{ checked.length ? t('wall.selected', { n: targets.length }) : t('wall.group') }}
        </button>
        <button v-if="canFullscreen" class="symbol" :title="t('wall.full')" :aria-label="t('wall.full')" @click="fullscreen">
          <svg viewBox="0 0 24 24"><path d="M3 9V3h6m6 0h6v6M3 15v6h6m6 0h6v-6"/></svg>
        </button>
      </header>
      <header v-else class="wall-bar">
        <button @click="focus = ''">‹ {{ t('wall.back') }}</button>
        <span>{{ t('wall.readonly') }}</span>
        <span class="space"></span>
        <template v-if="members.length > 1">
          <button @click="step(-1)">{{ t('wall.previous') }}</button>
          <button @click="step(1)">{{ t('wall.next') }}</button>
        </template>
      </header>

      <div v-if="members.length && !focus" class="wall-bar stats">
        <label><input type="checkbox" :disabled="!here.length" :checked="!!here.length && checkedHere === here.length"
                      :indeterminate="!!checkedHere && checkedHere < here.length" @change="selectPage"/>{{ t('wall.selectPage') }}</label>
        <template v-if="checked.length">
          <strong>{{ t('wall.selection', { n: checked.length }) }}</strong>
          <span v-if="otherCount">{{ t('wall.other', { n: otherCount }) }}</span>
          <span class="space"></span>
          <button v-if="selectedPreviews.length" @click="stopMany(selectedPreviews)">{{ t('wall.stopSelected', { n: selectedPreviews.length }) }}</button>
          <button @click="checked = []">{{ t('wall.clear') }}</button>
        </template>
        <template v-else>
          <strong>{{ t('wall.count', { n: members.length }) }}</strong>
          <span class="summary" :title="summary">{{ summary }}</span>
          <span v-if="activeCount" :title="t('wall.scope')">{{ t('wall.active', { n: activeCount }) }}</span>
          <button v-if="retry.length" @click="requestBatch(retry)">{{ t('wall.retry') }}</button>
          <button v-if="activeCount" data-testid="wall-stop" @click="stopAll">{{ t('wall.stop') }}</button>
          <button v-if="fit || here.length < size" @click="fit = !fit">{{ t(fit ? 'wall.show' : 'wall.hide') }}</button>
          <span>{{ t('wall.readonly') }}</span>
        </template>
      </div>
      <p v-if="error" role="alert">{{ t('wall.loadError') }} <button @click="refresh">{{ t('devices.refresh') }}</button></p>
      <p v-if="unsaved" role="alert">{{ t('wall.unsaved') }}</p>
      <div v-if="!members.length" class="wall-empty">
        <svg viewBox="0 0 24 24"><path d="M2 2h8v8H2zM14 2h8v8h-8zM2 14h8v8H2zM14 14h8v8h-8z"/></svg>
        <h2>{{ t('wall.noDevices') }}</h2>
        <p>{{ t('wall.hint') }}</p>
        <button class="primary" data-testid="wall-add" @click="show('add')">＋ {{ t('wall.add') }}</button>
      </div>
      <div v-else class="wall-cells" :class="{ focused: !!focus }" :style="{ '--columns': columns, '--rows': rows }"
           @pointerdown.capture="rotating = false">
        <article v-for="{id, index, visible} in tiles" v-show="visible" :key="id ? 'id-' + id : 'slot-' + index"
                 :data-device="id" :data-state="id && state(id)" class="wall-tile"
                 :class="{ checked: id && checked.includes(id), highlight: id && highlight === id, drop: dragging && dropIndex === index }"
                 @dragover.prevent="dropIndex = index" @drop.prevent="moveDevice(dragging, index)">
          <template v-if="id">
            <div class="tile-head">
              <input v-if="!focus" v-model="checked" type="checkbox" :value="id" :aria-label="title(id)"/>
              <span class="device-name" :title="title(id) + ' · ' + id + ' · ' + t('wall.drag')" :draggable="!focus"
                    @dragstart="dragging = id; $event.dataTransfer.setData('text/plain', id)"
                    @dragend="dragging = ''; dropIndex = -1">{{ title(id) }}</span>
              <i :title="t('wall.' + state(id))"></i>
              <button v-if="state(id) === 'live'" class="take-control" @click="control(id)">{{ t('wall.control') }}</button>
              <button class="more" :title="t('wall.more')" :aria-label="t('wall.more')" @click="show('more', id)">•••</button>
            </div>
            <div class="preview" :title="!focus ? t('wall.enlarge') : ''" :aria-label="title(id)" tabindex="0"
                 @click.self="highlight = id" @dblclick.self="locate(id, !focus)" @keydown.enter.self="locate(id, !focus)">
              <video v-if="stream(id)" v-show="state(id) === 'live'" :srcObject.prop="stream(id)" autoplay playsinline muted
                     @loadeddata="firstFrame(id, $event.target.srcObject)" @error="mediaError(id, $event.target.srcObject)"/>
              <template v-if="state(id) !== 'live'">
                <span>{{ t(loading && state(id) === 'unavailable' ? 'wall.pending' : 'wall.' + state(id)) }}</span>
                <button v-if="!['offline','unavailable'].includes(state(id))" @click="action(id)">
                  {{ t(active(id) ? 'user.cancel' : state(id) === 'auth' ? 'wall.enterCode' : state(id) === 'idle' ? 'wall.connect' : 'wall.retryOne') }}
                </button>
              </template>
            </div>
          </template>
          <button v-else class="vacant" :aria-label="t('wall.add')" @click="show('add', '', index)">
            <small>{{ String(index + 1).padStart(2, '0') }}</small>＋
          </button>
        </article>
      </div>
      <footer v-if="pages > 1 && !focus" class="wall-bar">
        <button v-if="!checked.length" :title="t('wall.noAuto')" @click="rotating = !rotating">{{ t(rotating ? 'wall.pause' : 'wall.rotate') }}</button>
        <span class="space"></span>
        <button data-testid="wall-prev" :disabled="!page" @click="step(-1)">{{ t('wall.prevPage') }}</button>
        <span>{{ t('wall.page', { page: page + 1, total: pages }) }}</span>
        <button data-testid="wall-next" :disabled="page + 1 >= pages" @click="step(1)">{{ t('wall.nextPage') }}</button>
      </footer>

      <dialog ref="dialog" aria-labelledby="wall-dialog-title" @cancel.prevent="close" @click.self="close">
        <form v-if="mode" @submit.prevent>
          <h3 id="wall-dialog-title">{{ t('wall.' + mode) }}</h3>
          <template v-if="mode === 'add' || mode === 'find'">
            <input v-model="query" autofocus type="search" :placeholder="t('wall.search')" :aria-label="t('wall.search')"
                   @keydown.enter.prevent="mode === 'find' && locate(candidates[0])"/>
            <div class="wall-picker">
              <p v-if="!candidates.length">{{ t(loading ? 'wall.pending' : query ? 'wall.noMatch' : 'wall.noMore') }}</p>
              <template v-for="id in candidates" :key="id">
                <label v-if="mode === 'add'">
                  <input v-model="chosen" type="checkbox" :value="id"/>
                  <span>{{ title(id) }} <small>{{ id }}</small></span>
                  <small v-if="state(id) === 'offline'">{{ t('wall.offline') }}</small>
                </label>
                <button v-else type="button" @click="locate(id)">{{ title(id) }} · {{ id }}</button>
              </template>
            </div>
          </template>
          <template v-else-if="mode === 'capacityTitle'">
            <p>{{ t('wall.capacityDetail', { total: batchSize, n: chosen.length }) }}</p>
            <div class="wall-picker">
              <p v-for="id in chosen" :key="id">{{ title(id) }} · {{ id }}</p>
            </div>
          </template>
          <template v-else-if="mode === 'manage'">
            <p>{{ t('wall.switchWarning') }}</p>
            <button v-for="kind in ['new','copy','rename','delete']" :key="kind" type="button"
                    :disabled="['new','copy'].includes(kind) ? work.groups.length >= 24 : work.active === 0"
                    @click="show(kind)">{{ t('wall.' + kind) }}</button>
          </template>
          <template v-else-if="['new','copy','rename'].includes(mode)">
            <input v-model="input" autofocus maxlength="32" :placeholder="t('wall.name')" :aria-label="t('wall.name')" @keydown.enter.prevent="saveGroup"/>
            <p v-if="input && !validName" role="alert">{{ t('wall.invalid') }}</p>
          </template>
          <p v-else-if="mode === 'delete'">{{ t('wall.deleteHint', { name: group.name }) }}</p>
          <template v-else-if="mode === 'more'">
            <p>{{ title(target) }} · {{ target }}</p>
            <button v-if="!focus" type="button" @click="locate(target, true)">{{ t('wall.expand') }}</button>
            <button v-if="state(target) === 'live'" class="primary" type="button" @click="controlFromMenu">{{ t('wall.control') }}</button>
            <button v-if="active(target)" type="button" @click="stop(target); close()">{{ t('wall.stopOne') }}</button>
            <select v-if="!focus" :value="moveTo" :aria-label="t('wall.position')" @change="moveDevice(target, Number($event.target.value))">
              <option v-for="n in size" :key="n" :value="startAt + n - 1">{{ t('wall.move', { n: startAt + n }) }}</option>
            </select>
            <button class="danger" type="button" @click="removeDevice">{{ t('wall.remove') }}</button>
          </template>
          <template v-else>
            <p>{{ title(target) }} · {{ target }}</p>
            <input v-model="input" autofocus type="password" autocomplete="off" :placeholder="t('wall.enterCode')"
                   :aria-label="t('wall.enterCode')" @keydown.enter.prevent="input.trim() && submitCode()"/>
            <small>{{ t('wall.oneTime') }}</small>
          </template>
          <div class="wall-bar">
            <span class="space"></span>
            <button type="button" @click="close">{{ t('user.cancel') }}</button>
            <button v-if="mode === 'add'" data-testid="wall-submit" class="primary" :disabled="!chosen.length" @click="addDevices">
              {{ t('wall.confirmAdd', { n: chosen.length }) }}
            </button>
            <button v-else-if="['new','copy','rename'].includes(mode)" class="primary" :disabled="!validName" @click="saveGroup">{{ t('account.save') }}</button>
            <button v-else-if="mode === 'capacityTitle'" class="primary" @click="begin(chosen); close()">{{ t('wall.connect') }}</button>
            <button v-else-if="mode === 'delete'" class="danger" @click="deleteGroup">{{ t('wall.delete') }}</button>
            <button v-else-if="['enterCode','control'].includes(mode)" class="primary" :disabled="!input.trim()" @click="submitCode">{{ t('wall.connect') }}</button>
          </div>
        </form>
      </dialog>
    </template>
  </section>
</template>

<script setup>
import { computed, inject, nextTick, onBeforeUnmount, ref, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { userApi } from '../api/userApi'
import { useWallCatalog } from '../utils/wallCatalog'
import { useWallSessions } from '../utils/useWallSessions'
import { addToWall, readWall, removeSlot, saveWall, swapSlots, wallKey } from '../utils/wallWorkspace'
import { openRemoteSession } from '../utils/remoteLauncher'

const { t } = useI18n()
const auth = inject('authState')
const login = inject('showLogin')
const toast = inject('showToast')
const root = ref(null)
const dialog = ref(null)
const stale = ref(false)
const scope = computed(() => auth.isLoggedIn && !stale.value
  ? wallKey(userApi.getServerUrl(), auth.userInfo?.id) : '')
const work = ref(readWall(scope.value))
const group = computed(() => work.value.groups[work.value.active])
const slots = computed(() => group.value.slots)
const members = computed(() => slots.value.filter(Boolean))
const size = computed(() => work.value.gridSize)
const page = ref(0)
const pages = computed(() => Math.max(1, Math.ceil(slots.value.length / size.value)))
const startAt = computed(() => page.value * size.value)
const here = computed(() => slots.value.slice(startAt.value, startAt.value + size.value).filter(Boolean))
const checked = ref([])
const checkedHere = computed(() => here.value.filter(id => checked.value.includes(id)).length)
const otherCount = computed(() => checked.value.length - checkedHere.value)
const focus = ref('')
const highlight = ref('')
const fit = ref(false)
const rotating = ref(false)
const dragging = ref('')
const dropIndex = ref(-1)
const mode = ref('')
const target = ref('')
const preferred = ref(-1)
const moveTo = ref(-1)
const query = ref('')
const chosen = ref([])
const batchSize = ref(0)
const input = ref('')
const unsaved = ref(false)
const { catalog, loading, error, refresh } = useWallCatalog(scope)
const { state, start, stop, stopMany, stopAll, stream, firstFrame, mediaError } = useWallSessions(catalog, members, scope)
const title = id => catalog.value.get(id)?.name || id
const active = id => ['connecting', 'queued', 'waiting', 'live'].includes(state(id))
const retryable = id => ['failed', 'timeout'].includes(state(id))
const activeCount = computed(() => members.value.filter(active).length)
const selectedPreviews = computed(() => checked.value.filter(active))
const retry = computed(() => members.value.filter(retryable))
const targets = computed(() => (checked.value.length ? checked.value : members.value)
  .filter(id => state(id) === 'idle' || retryable(id)))
const summary = computed(() => {
  const counts = new Map()
  for (const id of members.value) {
    const status = state(id)
    const key = status === 'waiting' ? 'connecting' : status === 'timeout' || status === 'limited' ? 'failed' : status
    counts.set(key, (counts.get(key) || 0) + 1)
  }
  return [...counts].map(([key, n]) => t('wall.' + key) + ' ' + n).join(' · ')
})
const fitting = computed(() => fit.value && here.value.length > 0)
const columns = computed(() => {
  const n = fitting.value ? here.value.length : size.value
  return focus.value || n === 1 ? 1 : n <= 4 ? 2 : 3
})
const rows = computed(() => focus.value ? 1 : Math.ceil((fitting.value ? here.value.length : size.value) / columns.value))
// Keep at most nine video elements across pages. Preserve the element by
// device ID while dragging, focusing or rotating, including off-page streams.
const tiles = computed(() => {
  const cells = []
  for (let index = 0; index < Math.max(slots.value.length, startAt.value + size.value); index++) {
    const id = slots.value[index] || ''
    const visible = focus.value ? id === focus.value
      : index >= startAt.value && index < startAt.value + size.value && (id || !fitting.value)
    if (visible || (id && stream(id))) cells.push({ id, index, visible: !!visible })
  }
  return cells
})
const candidates = computed(() => {
  const term = query.value.trim().toLowerCase()
  const ids = mode.value === 'find' ? members.value : [...catalog.value.keys()].filter(id => !members.value.includes(id))
  return ids.filter(id => (title(id) + ' ' + id).toLowerCase().includes(term))
})
const validName = computed(() => {
  const name = input.value.trim().toLowerCase()
  return name && !work.value.groups.some((g, i) =>
    (mode.value !== 'rename' || i !== work.value.active) && (g.name || t('wall.default')).toLowerCase() === name)
})

function close() {
  dialog.value?.close()
  mode.value = input.value = target.value = query.value = ''
  chosen.value = []
}
async function show(kind, id = '', slot = -1) {
  rotating.value = false
  mode.value = kind
  input.value = kind === 'rename' ? group.value.name : ''
  target.value = id
  preferred.value = slot
  moveTo.value = slots.value.indexOf(id)
  query.value = ''
  chosen.value = []
  await nextTick()
  if (!dialog.value?.open && mode.value) dialog.value?.showModal()
  dialog.value?.querySelector('[autofocus]')?.focus()
}
function resetView() {
  close()
  stopAll()
  rotating.value = false
  checked.value = []
  focus.value = highlight.value = dragging.value = ''
  page.value = 0
  dropIndex.value = -1
}
watch(scope, key => {
  resetView()
  work.value = readWall(key)
  unsaved.value = false
}, { flush: 'sync' })
watch(work, layout => {
  if (scope.value) unsaved.value = !saveWall(scope.value, layout)
}, { deep: true, flush: 'post' })

function changeGroup(index) {
  if (work.value.active === index) return
  resetView()
  work.value.active = index
}
function saveGroup() {
  if (!validName.value) return
  const name = input.value.trim()
  if (mode.value === 'rename') group.value.name = name
  else {
    if (work.value.groups.length >= 24) return
    work.value.groups.push({ name, slots: mode.value === 'copy' ? slots.value.slice() : [] })
    changeGroup(work.value.groups.length - 1)
  }
  close()
}
function deleteGroup() {
  const old = work.value.active
  if (!old) return
  changeGroup(0)
  work.value.groups.splice(old, 1)
}
function locate(id, zoom = false) {
  const index = slots.value.indexOf(id)
  if (!id || index < 0) return
  rotating.value = false
  highlight.value = id
  page.value = Math.floor(index / size.value)
  focus.value = zoom ? id : ''
  close()
  nextTick(() => root.value?.querySelector('.highlight')?.scrollIntoView({ block: 'nearest' }))
}
function addDevices() {
  const ids = chosen.value.filter(id => catalog.value.has(id))
  const result = addToWall(slots.value, ids, size.value, page.value, preferred.value)
  if (result.first < 0) return
  group.value.slots = result.slots
  locate(result.slots[result.first])
}
function removeDevice() {
  const id = target.value
  checked.value = checked.value.filter(item => item !== id)
  group.value.slots = removeSlot(slots.value, slots.value.indexOf(id))
  page.value = Math.min(page.value, pages.value - 1)
  focus.value = ''
  close()
}
function moveDevice(id, to) {
  if (!id || !members.value.includes(id)) return
  group.value.slots = swapSlots(slots.value, slots.value.indexOf(id), to)
  locate(id)
}
function setGrid(value) {
  const anchor = here.value.includes(highlight.value) ? slots.value.indexOf(highlight.value) : startAt.value
  rotating.value = fit.value = false
  work.value.gridSize = value
  page.value = Math.floor(anchor / value)
}
function step(direction) {
  rotating.value = false
  if (focus.value) {
    const ids = members.value
    locate(ids[(ids.indexOf(focus.value) + direction + ids.length) % ids.length], true)
  } else page.value = Math.min(pages.value - 1, Math.max(0, page.value + direction))
}
function selectPage() {
  const rest = checked.value.filter(id => !here.value.includes(id))
  checked.value = checkedHere.value === here.value.length ? rest : rest.concat(here.value)
}
watch([checked, pages], () => {
  if (checked.value.length || pages.value < 2) rotating.value = false
})
watch(rotating, (enabled, _, clean) => {
  if (!enabled) return
  const timer = setInterval(() => {
    if (!document.hidden && rotating.value) page.value = (page.value + 1) % pages.value
  }, 10000)
  clean(() => clearInterval(timer))
})

function requestBatch(ids) {
  const remaining = 9 - activeCount.value
  if (!remaining) return toast(t('wall.limit'), 'error')
  if (ids.length <= remaining) return begin(ids)
  show('capacityTitle')
  batchSize.value = ids.length
  chosen.value = ids.slice(0, remaining)
}
function begin(ids, code = '') {
  rotating.value = false
  for (const id of ids) {
    if (!start(id, code)) {
      toast(t('wall.limit'), 'error')
      break
    }
  }
}
function action(id) {
  if (state(id) === 'auth') show('enterCode', id)
  else if (active(id)) stop(id)
  else begin([id])
}
let controlAttempt
async function control(id, manualCode = '') {
  const device = catalog.value.get(id)
  if (!device || device.offline || controlAttempt) return
  const accessCode = manualCode || device.accessCode
  if (!accessCode) return show('control', id)
  const request = controlAttempt = new AbortController()
  try {
    const result = await userApi.verifyAccessCode(id, accessCode, { signal: request.signal })
    if (request.signal.aborted || !members.value.includes(id) || state(id) !== 'live') return
    if (result.ok && result.data?.signal_token) {
      const opened = openRemoteSession({
        deviceId: id, signalToken: result.data.signal_token, accessCode,
        remoteOs: device.remoteOs, separateWindow: true,
      })
      if (!opened) toast(t('wall.controlError'), 'error')
    } else if (result.code === 'INVALID_CODE') {
      toast(t('wall.controlError'), 'error')
      show('control', id)
    } else toast(t('wall.controlError'), 'error')
  } catch {
    if (!request.signal.aborted) toast(t('wall.controlError'), 'error')
  } finally {
    if (request === controlAttempt) controlAttempt = null
  }
}
function controlFromMenu() {
  const id = target.value
  close()
  control(id)
}
function cancelControl() {
  controlAttempt?.abort()
  controlAttempt = null
}
watch([scope, group], cancelControl, { flush: 'sync' })
function submitCode() {
  if (mode.value === 'control') control(target.value, input.value.trim())
  else begin([target.value], input.value.trim())
  close()
}
async function fullscreen() {
  try {
    if (document.fullscreenElement) await document.exitFullscreen()
    else await root.value.requestFullscreen()
  } catch { /* Fullscreen can be disabled by an embedding page. */ }
}
const canFullscreen = document.fullscreenEnabled
function onKey(event) {
  if (!scope.value || mode.value || event.defaultPrevented || document.querySelector('.dialog-overlay,.user-menu-overlay')) return
  if (event.key === 'Escape') {
    if (focus.value) focus.value = ''
    else if (checked.value.length) checked.value = []
    else rotating.value = false
  } else if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'f') {
    event.preventDefault()
    show('find')
  } else if (['PageUp', 'PageDown'].includes(event.key) && !event.target.closest('select,input')) {
    event.preventDefault()
    step(event.key === 'PageDown' ? 1 : -1)
  }
}
function checkAccount(event) {
  if (!scope.value) return
  if (!event.key || ['quickdesk_signaling_url', 'quickdesk_user_info', 'quickdesk_user_access_token'].includes(event.key)) {
    if (!userApi.isLoggedIn() || wallKey(userApi.getServerUrl(), userApi.getUserInfo()?.id) !== scope.value)
      stale.value = true
  }
}
window.addEventListener('storage', checkAccount)
window.addEventListener('keydown', onKey)
onBeforeUnmount(() => {
  cancelControl()
  window.removeEventListener('storage', checkAccount)
  window.removeEventListener('keydown', onKey)
})
</script>

<style scoped>
.screen-wall {
  --line: rgba(175, 198, 230, .2);
  --muted: #afbdd2;
  --blue: #146dc7;
  display: flex; flex-direction: column; gap: 10px; min-height: 100%;
  height: 100%; color-scheme: dark; container-type: inline-size; color: #eff4ff; font-size: 13px;
}
.screen-wall:fullscreen { padding: 12px; background: var(--bg-primary); overflow: auto; }
.wall-bar, .tile-head, label { display: flex; gap: 8px; align-items: center; }
.wall-bar { flex-wrap: wrap; color: var(--muted); }
.wall-bar strong, label, h3 { color: #eff4ff; }
.space, .summary, .device-name { flex: 1; min-width: 0; }
.summary, .device-name { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.summary { flex-basis: 140px; }
button, select, input:not([type="checkbox"]) {
  background: #25324b; color: #eff4ff; border: 1px solid var(--line);
  border-radius: 6px; min-height: 34px; padding: 6px 10px; max-width: 100%; font: inherit;
}
button, select, label, input[type="checkbox"] { cursor: pointer; }
input[type="checkbox"] { width: 16px; height: 16px; flex: none; accent-color: #358fed; }
select { padding-right: 7px; }
select.groups { width: 170px; }
button { font-weight: 550; }
button:hover:not(:disabled) { background: #35476b; }
button.primary { background: var(--blue); border-color: #388be0; color: white; }
button.primary:hover:not(:disabled) { background: #207bd7; }
button:disabled { opacity: .5; cursor: default; }
button.danger, [role="alert"] { color: #ffadb4; }
:focus-visible { outline: 2px solid #84c9ff; outline-offset: -2px; }
.stats button, footer button { min-height: 29px; padding: 4px 8px; }
.symbol { display: grid; place-items: center; padding: 6px 8px; }
svg { width: 18px; height: 18px; stroke: currentColor; stroke-width: 1.75; fill: none; }
.wall-empty { flex: 1; display: grid; align-content: center; justify-items: center; gap: 14px;
  text-align: center; padding: 24px; border-radius: 10px; border: 1px solid var(--line); background: #1c2740; }
.wall-empty svg { width: 36px; height: 36px; color: var(--muted); }
p, small { color: var(--muted); overflow-wrap: anywhere; }
.wall-cells { display: grid; flex: 1 0 auto; min-height: calc(var(--rows) * 148px);
  grid-template-columns: repeat(var(--columns), minmax(0, 1fr));
  grid-template-rows: repeat(var(--rows), minmax(0, 1fr)); gap: 8px; }
.wall-tile { min-width: 0; min-height: 0; overflow: hidden; border-radius: 8px;
  border: 1px solid var(--line); display: flex; flex-direction: column;
  background: #202c44; container-type: inline-size; }
.wall-tile.highlight, .wall-tile.checked, .wall-tile.drop { border-color: #55acff; box-shadow: inset 0 0 0 1px #55acff; }
.tile-head { min-height: 36px; padding: 2px 6px 2px 10px; }
.device-name { font-weight: 500; cursor: grab; }
.tile-head i { width: 7px; height: 7px; border-radius: 50%; background: var(--muted); }
[data-state="live"] i { background: #4bd4a3; }
[data-state="failed"] i, [data-state="timeout"] i, [data-state="auth"] i, [data-state="limited"] i { background: #ff939b; }
[data-state="waiting"] i, [data-state="connecting"] i, [data-state="queued"] i { background: #edbb63; }
.more, .take-control { min-height: 28px; padding: 3px 7px; font-size: 12px; background: transparent; border: 0; }
.take-control { color: #92ceff; }
.preview { flex: 1; min-height: 0; background: #0c121d; position: relative; margin: 0 3px 3px;
  border-radius: 4px; display: flex; flex-direction: column; gap: 8px; align-items: center;
  justify-content: center; text-align: center; color: #c4cee0; cursor: zoom-in; }
.preview span, video { pointer-events: none; }
.preview button { min-height: 28px; }
.focused .preview { cursor: zoom-out; }
video { position: absolute; width: 100%; height: 100%; object-fit: contain; inset: 0; }
.vacant { position: relative; flex: 1; border: none; background: #1a2338; color: #667690; font-size: 24px; }
.vacant small { position: absolute; top: 10px; left: 12px; font-size: 12px; opacity: .6; }
.vacant:hover { color: white; }
dialog { margin: auto; width: min(430px, 94vw); border-radius: 12px; background: #1d2942;
  color: #f5f7ff; border: 1px solid var(--line); box-shadow: 0 16px 50px #0005; }
dialog::backdrop { background: #060a15af; }
form { display: flex; flex-direction: column; gap: 12px; padding: 20px; max-height: 86dvh; overflow: auto; }
.wall-picker { display: grid; overflow: auto; min-height: 76px; max-height: 45dvh; align-content: start; gap: 3px; }
.wall-picker label, .wall-picker button { overflow-wrap: anywhere; padding: 10px; border-radius: 6px; text-align: left; }
.wall-picker label:hover { background: #263653; }
.wall-picker label span { flex: 1; }
.wall-picker small { display: block; }
@container (max-width: 650px) {
  .wall-bar { gap: 6px; }
  .wall-bar .space { display: none; }
  .wall-bar .summary { flex: 1 1 100px; white-space: normal; overflow-wrap: anywhere; }
  select.groups { flex: 1; min-width: 106px; }
  .wall-cells:not(.focused) { grid-template-columns: repeat(min(2, var(--columns)), minmax(0,1fr)); grid-template-rows: none;
    grid-auto-rows: minmax(152px, 1fr); }
}
@container (max-width: 425px) {
  .wall-cells:not(.focused) { grid-template-columns: 1fr; grid-auto-rows: minmax(calc(56cqw + 34px), 1fr); }
  .tile-head { min-height: 40px; }
  .wall-bar .summary { font-size: 12px; }
  button { min-height: 36px; }
}
@container (max-width: 255px) {
  .take-control { display: none; }
}
</style>
