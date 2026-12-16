<template>
  <ConfigFrame :state="state" :title="t('settings.title')" :subtitle="t('ops.siteScope')" :save-label="t('settings.saveSettings')" @save="save" @reset="reset">
    <div v-if="form" class="settings-grid">
      <nav class="config-nav" :aria-label="t('settings.title')">
        <button v-for="item in sections" :key="item.id" type="button" :class="{chosen:item.id===section}"
          :aria-current="item.id===section?'page':undefined" @click="showSection(item.id)">
          <el-icon><component :is="item.icon"/></el-icon>{{ t(item.title) }}
          <span v-if="item.fields.some(k=>k in patch)" :aria-label="t('ops.changed')" class="modified"></span>
        </button>
      </nav>
      <el-card shadow="never" class="config-panel">
        <template #header>
          <h3>{{ t(active.title) }}</h3>
          <el-tag v-if="section==='sms'" :type="smsReady?'success':'info'" effect="plain">{{ t(smsReady?'ops.smsReady':'ops.smsOff') }}</el-tag>
        </template>
        <template v-if="section==='general'">
          <ConfigField name="site_name" :label="t('settings.siteName')" :hint="t('ops.siteNameHint')" :error="invalid('site_name')">
            <el-input id="config-site_name" v-model="form.site_name" placeholder="QuickDesk" maxlength="100" show-word-limit/>
          </ConfigField>
          <ConfigField name="site_enabled" :label="t('settings.siteEnabled')" :hint="t('ops.siteEnabledHint')">
            <el-switch id="config-site_enabled" v-model="form.site_enabled" :aria-label="t('settings.siteEnabled')"/>
            <span class="switch-text">{{ t(form.site_enabled?'common.enabled':'common.disabled') }}</span>
          </ConfigField>
        </template>
        <template v-else-if="section==='ice'">
          <ConfigField name="turn_urls" :label="t('ops.turn')" :hint="t('ops.turnHint')" :error="invalid('turn_urls')">
            <ListEditor name="turn_urls" v-model="form.turn_urls" :label="t('ops.turn')" placeholder="turn:relay.example.com:3478?transport=udp" :add-text="t('ops.addTurn')" :invalid-index="indexFor('turn_urls')"/>
          </ConfigField>
          <ConfigField name="turn_auth_secret" :label="t('ops.turnSecret')" :hint="t('ops.turnSecretHint')" :error="invalid('turn_auth_secret')">
            <SecretInput name="turn_auth_secret" v-model="form.turn_auth_secret" v-model:clear="form.clear.turn_auth_secret" :stored="form.secret_flags.turn_auth_secret"/>
            <div v-if="form.turn_urls.length && !hasSecret('turn_auth_secret')" class="field-error">{{ t('ops.turnMissing') }}</div>
          </ConfigField>
          <ConfigField name="turn_credential_ttl" :label="t('ops.turnTTL')" :hint="t('ops.turnTTLHint')" :error="invalid('turn_credential_ttl')">
            <div class="ops-actions">
              <el-input-number id="config-turn_credential_ttl" v-model="form.turn_credential_ttl" :min="300" :max="604800" :precision="0" :step="3600" controls-position="right"/>
              <span class="dim">{{ t('ops.seconds') }}<template v-if="form.turn_credential_ttl"> · {{ duration }}</template></span>
            </div>
          </ConfigField>
          <ConfigField name="stun_urls" :label="t('ops.stun')" :hint="t('ops.stunHint')" :error="invalid('stun_urls')">
            <ListEditor name="stun_urls" v-model="form.stun_urls" :label="t('ops.stun')" placeholder="stun:stun.example.com:3478" :add-text="t('ops.addStun')" :invalid-index="indexFor('stun_urls')"/>
          </ConfigField>
        </template>
        <template v-else-if="section==='security'">
          <ConfigField name="api_key" :label="t('ops.apiKey')" :hint="t('ops.apiKeyHint')" :error="invalid('api_key')">
            <SecretInput name="api_key" v-model="form.api_key" v-model:clear="form.clear.api_key" :stored="form.secret_flags.api_key"/>
          </ConfigField>
          <ConfigField name="allowed_origins" :label="t('ops.origins')" :hint="t('ops.originsHint')" :error="invalid('allowed_origins')">
            <ListEditor name="allowed_origins" v-model="form.allowed_origins" :label="t('ops.origins')" placeholder="https://desk.example.com" :add-text="t('ops.addOrigin')" :invalid-index="indexFor('allowed_origins')"/>
          </ConfigField>
          <ConfigField name="admin_ip_whitelist" :label="t('settings.ipWhitelist')" :hint="t('settings.ipWhitelistTip')" :error="invalid('admin_ip_whitelist')">
            <template #help><p v-if="form.client_ip">{{ t('ops.currentIP',{ip:form.client_ip}) }}</p></template>
            <ListEditor name="admin_ip_whitelist" v-model="form.admin_ip_whitelist" :label="t('settings.ipWhitelist')" placeholder="192.168.1.0/24" :add-text="t('settings.addIp')" :invalid-index="indexFor('admin_ip_whitelist')"/>
          </ConfigField>
        </template>
        <template v-else>
          <ConfigField name="sms_access_key_id" :label="t('ops.smsId')" :hint="t('ops.smsHint')">
            <el-input id="config-sms_access_key_id" v-model="form.sms_access_key_id" maxlength="200" placeholder="AccessKey ID"/>
          </ConfigField>
          <ConfigField name="sms_access_key_secret" :label="t('ops.smsSecret')" :error="invalid('sms_access_key_secret')">
            <SecretInput name="sms_access_key_secret" v-model="form.sms_access_key_secret" v-model:clear="form.clear.sms_access_key_secret" :max="200" :stored="form.secret_flags.sms_access_key_secret"/>
          </ConfigField>
          <ConfigField name="sms_sign_name" :label="t('ops.signature')" :hint="t('ops.signatureHint')">
            <el-input id="config-sms_sign_name" v-model="form.sms_sign_name" maxlength="100" placeholder="QuickDesk"/>
          </ConfigField>
          <ConfigField name="sms_template_code" :label="t('ops.smsTemplate')" :hint="t('ops.smsTemplateHint')">
            <el-input id="config-sms_template_code" v-model="form.sms_template_code" maxlength="200" placeholder="SMS_123456789"/>
          </ConfigField>
        </template>
      </el-card>
    </div>
  </ConfigFrame>
</template>

<script setup>
import { ref, reactive, computed, nextTick, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessageBox } from 'element-plus'
import { Setting, Connection, Lock, ChatLineRound } from '@element-plus/icons-vue'
import { useSettingsStore } from '../stores/settings.js'
import { getAdminSettings, updateSettings } from '../api/settings.js'
import ConfigFrame from '../components/ConfigFrame.vue'
import ConfigField from '../components/ConfigField.vue'
import SecretInput from '../components/SecretInput.vue'
import ListEditor from './ListEditor.vue'
import { useConfig } from '../composables/useConfig.js'
import { decodeSettings, settingsPatch, validateSettings } from '../utils/configuration.js'

const { t } = useI18n()
const site = useSettingsStore()
const state = reactive(useConfig({read:getAdminSettings,decode:decodeSettings,write:updateSettings,afterSave:site.updateSettings}))
const form = computed(()=>state.form)
const patch = computed(()=>form.value ? settingsPatch(form.value,state.baseline) : {})
const sections = [
  { id:'general',title:'settings.basic',icon:Setting,fields:['site_name','site_enabled'] },
  { id:'ice',title:'ops.network',icon:Connection,fields:['turn_urls','turn_auth_secret','turn_credential_ttl','stun_urls'] },
  { id:'security',title:'settings.security',icon:Lock,fields:['api_key','allowed_origins','admin_ip_whitelist'] },
  { id:'sms',title:'settings.sms',icon:ChatLineRound,fields:['sms_access_key_id','sms_access_key_secret','sms_sign_name','sms_template_code'] }
]
const section = ref('general')
const active = computed(()=>sections.find(item=>item.id===section.value))
const issue = ref([])
function invalid(key) { return issue.value[0]===key ? t(issue.value[1],{n:(issue.value[2]??0)+1}) : '' }
function indexFor(key) { return issue.value[0]===key ? issue.value[2] : undefined }
function hasSecret(key) { return !form.value.clear[key] && (form.value[key] || form.value.secret_flags[key]) }
const smsReady = computed(()=>form.value && form.value.sms_access_key_id.trim() && hasSecret('sms_access_key_secret')
  && form.value.sms_sign_name.trim() && form.value.sms_template_code.trim())
const duration = computed(()=>{
  const ttl = form.value.turn_credential_ttl
  return ttl%3600===0 ? t('ops.hours',{n:ttl/3600}) : t('ops.minutes',{n:Math.round(ttl/60)})
})
watch(form, ()=>{issue.value=[]},{deep:true})
function showSection(id) {
  section.value = id
  document.querySelector('.app-main')?.scrollTo({top:0})
}
function reset() {
  issue.value=[]
  state.reset()
}
async function save() {
  const bad=validateSettings(form.value,state.baseline)
  if (bad) {
    issue.value=bad
    showSection(sections.find(s=>s.fields.includes(bad[0])).id)
    await nextTick()
    const row=document.querySelector('[data-field="'+bad[0]+'"]')
    row?.querySelectorAll('input')[bad[2]??0]?.focus()
    return
  }
  const payload={...patch.value}
  if (!Object.keys(payload).length) return reset()
  const affected = sections.filter(s=>s.fields.some(k=>k in payload)).map(s=>t(s.title))
  const warnings=[]
  if ('api_key' in payload || 'allowed_origins' in payload) warnings.push(t('ops.accessImpact'))
  if ('admin_ip_whitelist' in payload) warnings.push(t('ops.adminImpact'))
  if (Object.keys(payload).some(k=>k.startsWith('turn_') || k==='stun_urls')) warnings.push(t('ops.iceImpact'))
  if (Object.keys(payload).some(k=>k.startsWith('sms_')) && !smsReady.value) warnings.push(t('ops.smsOff'))
  if (warnings.length || affected.length>1) {
    try {
      await ElMessageBox.confirm([affected.join(' · '),...warnings].join('\n'),t('ops.review'),{
        type:'warning',confirmButtonText:t('common.save'),cancelButtonText:t('common.cancel'),
        customClass:'review-change'
      })
    } catch { return }
  }
  await state.save(payload)
}
</script>

<style scoped>
.settings-grid { display:grid; grid-template-columns:202px minmax(0,1fr); align-items:start; gap:18px }
.config-nav { display:grid; gap:4px; padding:8px; border:1px solid var(--line); border-radius:12px; background:white; position:sticky; top:72px }
.config-nav button { color:#455670; display:flex; align-items:center; gap:10px; padding:12px; border:0; background:none; border-radius:7px; font-size:14px; text-align:left }
.config-nav button:hover { background:var(--canvas) }
.config-nav button.chosen { color:var(--accent); font-weight:600; background:#edf4ff }
.config-nav .el-icon { font-size:17px }
.modified { margin-left:auto; width:7px; height:7px; background:#c57c15; border-radius:50% }
.switch-text { margin-left:10px; color:var(--muted) }
@media(max-width:1130px) {
  .settings-grid { grid-template-columns:minmax(0,1fr); gap:12px }
  .config-nav { position:static; grid-template-columns:repeat(4,minmax(0,1fr)) }
  .config-nav button { padding:9px; gap:6px; font-size:13px }
}
@media(max-width:620px) {
  .config-nav { grid-template-columns:repeat(2,minmax(0,1fr)) }
}
</style>
