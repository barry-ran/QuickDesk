<template>
  <dialog ref="panel" aria-labelledby="invitation-title" @close="clear">
    <header><h3 id="invitation-title">{{ tr('临时邀请', 'Invitations') }} · {{ device }}</h3>
      <button type="button" @click="panel.close()">{{ tr('关闭', 'Close') }}</button>
    </header>
    <nav>
      <button :disabled="busy" :aria-pressed="!trusted" @click="selectTab(false)">{{ tr('邀请','Invitations') }}</button>
      <button :disabled="busy" :aria-pressed="trusted" @click="selectTab(true)">{{ tr('可信设备','Trusted devices') }}</button>
    </nav>
    <form v-if="!trusted" @submit.prevent="create">
      <label>{{ tr('权限', 'Access') }}
        <select v-model="role">
          <option v-for="key of ['view','file','control']" :key="key" :value="key">{{ label(key) }}</option>
        </select>
      </label>
      <label>{{ tr('有效期', 'Valid for') }}
        <select v-model.number="expires">
          <option v-for="[seconds,text] in periods" :key="seconds" :value="seconds">{{ text }}</option>
        </select>
      </label>
      <label>{{ tr('可用次数', 'Uses') }}<input type="number" required min="1" max="20" v-model.number="uses"/></label>
      <button class="primary" :disabled="busy || unsupported">{{ tr('生成邀请码', 'Create code') }}</button>
    </form>
    <p v-if="message" role="status">{{ message }}</p>
    <section v-if="created">
      <p>{{ tr('关闭后不再显示此码。请仅分享给受邀人。', 'This code disappears on close. Share only with the intended recipient.') }}</p>
      <code>{{ created.code }}</code>
      <button @click="copy">{{ tr('复制邀请码', 'Copy code') }}</button>
    </section>
    <div v-for="row in items" :key="row.id" class="item">
      <span v-if="trusted">{{ row.name }} · {{ label(row.role) }}<br/>
        {{ tr('到期','Expires') }} {{ date(row.expires_at) }}<br/>
        {{ tr('最近使用','Last used') }} {{ row.last_used_at ? date(row.last_used_at) : '—' }}
      </span>
      <span v-else>{{ label(row.role) }} · {{ row.remaining }}/{{ row.max_uses }} · {{ date(row.expires_at) }}</span>
      <button :disabled="busy" @click="revoke(row.id)">{{ tr('撤销', 'Revoke') }}</button>
    </div>
    <button v-if="!busy && !unsupported" @click="load">{{ tr('刷新', 'Refresh') }}</button>
  </dialog>
</template>

<script setup>
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { userApi } from '../api/userApi.js'
import { useCredentialScope } from '../utils/useCredentialScope.js'
const { locale } = useI18n()
const tr = (zh, en) => locale.value.startsWith('zh') ? zh : en
const panel = ref(null), device = ref(''), role = ref('view'), expires = ref(300), uses = ref(1)
const trusted = ref(false)
function selectTab(value) {
  trusted.value = value
  created.value = null
  unsupported.value = false
  items.value = []
  load()
}
const created = ref(null), message = ref(''), items = ref([]), busy = ref(false), unsupported = ref(false)
const periods = computed(() => [[300, tr('5 分钟','5 min')], [1800, tr('30 分钟','30 min')],
  [3600, tr('1 小时','1 hour')], [86400, tr('24 小时','24 hours')]])
const label = value => ({ view: tr('仅观看','View only'), file: tr('仅传文件','Files only'),
  control: tr('远程控制','Control') })[value]
const date = value => new Date(typeof value === 'number' && value < 1e12 ? value * 1000 : value).toLocaleString()
const scope = useCredentialScope(() => {
  clear()
  panel.value?.close()
})
function clear() {
  trusted.value = false
  scope.cancel()
  device.value = message.value = ''
  role.value = 'view'
  expires.value = 300
  uses.value = 1
  created.value = null
  items.value = []
  busy.value = unsupported.value = false
}
async function run(task, apply) {
  const request = scope.begin({ requireOwner: true })
  if (!request.current()) {
    clear()
    panel.value?.close()
    return
  }
  busy.value = true
  message.value = ''
  const result = await task(request.signal).catch(() => ({ ok: false }))
  if (!request.current()) {
    if (!request.signal.aborted) { clear(); panel.value?.close() }
    return
  }
  busy.value = false
  if (result.ok) return apply(result.data)
  unsupported.value = [404, 405, 501].includes(result.status)
  message.value = unsupported.value ? tr('服务器不支持临时邀请或设备不可用。','Invitations unavailable on this server or device.')
    : result.error || tr('操作失败，请重试。','Request failed. Try again.')
}
const load = () => run(signal => trusted.value ? userApi.listTrusted(device.value, signal) : userApi.listInvitations(device.value, signal), data => {
  items.value = data?.items || []
  if (created.value && !items.value.some(row => row.id === created.value.id && row.remaining > 0)) created.value = null
})
function create() {
  if (busy.value || unsupported.value) return
  run(signal => userApi.createInvitation(device.value, { role: role.value, expires_in: expires.value, max_uses: uses.value }, signal),
    data => { created.value = data; load() })
}
function revoke(id) {
  if (!confirm(tr('撤销后无法再用此授权连接。确认撤销？', 'Revoke this access?'))) return
  run(signal => trusted.value ? userApi.revokeTrust(device.value,id,signal) : userApi.revokeInvitation(device.value, id, signal), () => {
    if (created.value?.id === id) created.value = null
    load()
  })
}
async function copy() {
  if (!scope.ownerMatches()) { clear(); panel.value?.close(); return }
  const id = created.value?.id
  if (!id) return
  try {
    await navigator.clipboard.writeText(created.value.code)
    if (created.value?.id === id) message.value = tr('已复制','Copied')
  } catch {
    if (created.value?.id === id) message.value = tr('请手动复制上方邀请码。','Select and copy the code manually.')
  }
}
defineExpose({ open(id) {
  clear()
  device.value = id
  panel.value.showModal()
  load()
} })
</script>

<style scoped>
dialog { width: min(94vw, 550px); max-height: 88dvh; border: 1px solid var(--border); color: inherit;
  background: var(--bg-card); border-radius: 12px; padding: 18px; margin: auto; }
dialog::backdrop { background: #070c17ac; }
header, form, .item, section { display: flex; gap: 10px; align-items: center; justify-content: space-between;
  flex-wrap: wrap; padding: 12px 0; font-size: 13px; border-bottom: 1px solid var(--border); }
label { display: grid; gap: 5px; }
button, select, input { color: inherit; background: #223552; border: 1px solid var(--border); border-radius: 6px; padding: 8px; }
button { cursor: pointer; }
nav { display:flex; gap:8px; margin-top:8px; }
nav button[aria-pressed=true] { border-color:#6daaff; }
.primary { background: #1569be; align-self: end; }
button:disabled { opacity: .55; }
code { user-select: all; overflow-wrap: anywhere; }
p { font-size: 13px; padding: 10px 0; }
</style>
