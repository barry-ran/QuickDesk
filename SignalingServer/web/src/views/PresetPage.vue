<template>
  <ConfigFrame :state="state" :title="t('nav.preset')" :subtitle="t('ops.distribution')" :save-label="t('preset.saveConfig')" @reset="reset" @save="save">
    <template v-if="form">
      <el-card shadow="never">
        <template #header><h3><el-icon><Monitor /></el-icon>{{ t('ops.clientPolicy') }}</h3></template>
        <ConfigField name="min_version" :label="t('preset.minVersion')" :hint="t('ops.versionHint')" :error="invalid('min_version')">
          <el-input id="config-min_version" v-model="form.min_version" clearable maxlength="20" :placeholder="t('preset.minVersionPlaceholder')"/>
        </ConfigField>
        <ConfigField name="webclient_url" :label="t('ops.webAddress')" :hint="t('ops.webHint')" :error="invalid('webclient_url')">
          <el-input id="config-webclient_url" v-model="form.webclient_url" clearable maxlength="500" placeholder="https://desk.example.com"/>
        </ConfigField>
      </el-card>
      <el-card shadow="never">
        <template #header>
          <h3><el-icon><Bell /></el-icon>{{ t('ops.clientContent') }}</h3>
          <el-radio-group v-model="language" :aria-label="t('ops.contentLanguage')" @change="issue=[]">
            <el-radio-button value="zh_CN">简体中文</el-radio-button>
            <el-radio-button value="en_US">English</el-radio-button>
          </el-radio-group>
        </template>
        <ConfigField name="notice" :label="t('preset.announcementContent')" :hint="t('ops.announcementHint')">
          <el-input id="config-notice" v-model="form.notice[language]" type="textarea" :rows="3"
            :placeholder="t('ops.noticeExample')" />
          <div v-if="preview" class="notice-preview">
            <el-icon><Bell /></el-icon>
            <span>{{ preview }}</span>
            <small>{{ t(form.notice[language]?'ops.preview':'ops.englishFallback') }}</small>
          </div>
        </ConfigField>
        <ConfigField name="links" :label="t('preset.navLinks')" :hint="t('ops.linksHint')" :error="invalid('links')">
          <LinkEditor :key="language" v-model="form.links[language]"/>
          <p class="page-caption" v-if="!form.links[language].length && language==='zh_CN' && form.links.en_US.length">{{ t('ops.linkFallback') }}</p>
        </ConfigField>
      </el-card>
    </template>
  </ConfigFrame>
</template>
<script setup>
import { computed, ref, reactive, nextTick, watch } from 'vue'
import { useI18n } from 'vue-i18n'
import { ElMessageBox } from 'element-plus'
import { Monitor, Bell } from '@element-plus/icons-vue'
import { getPreset, updatePreset } from '../api/preset.js'
import ConfigFrame from '../components/ConfigFrame.vue'
import ConfigField from '../components/ConfigField.vue'
import LinkEditor from './LinkEditor.vue'
import { useConfig } from '../composables/useConfig.js'
import { decodePreset, encodePreset, validatePreset } from '../utils/configuration.js'

const {t,locale}=useI18n()
const state=reactive(useConfig({read:getPreset,decode:decodePreset,write:updatePreset}))
const form=computed(()=>state.form)
const language=ref(locale.value==='en-US'?'en_US':'zh_CN')
const issue=ref([])
const preview=computed(()=>{
  const notices=form.value?.notice
  const raw=notices?.[language.value] || notices?.en_US || ''
  // Inert template, never attach server-supplied markup to the document.
  const box=document.createElement('template')
  box.innerHTML=raw
  return box.content.textContent.trim()
})
watch(form,()=>{issue.value=[]},{deep:true})
function invalid(name) {
  if (issue.value[0]!==name) return ''
  const [,key,index] = issue.value
  return (index==null?'':t('ops.itemNumber',{n:index+1})+' · ')+t(key)
}
function reset() {
  issue.value=[]
  state.reset()
}
async function save() {
  const problem=validatePreset(form.value)
  if(problem) {
    issue.value=problem
    const [field,,index,lang,key] = problem
    if(lang) language.value=lang
    await nextTick()
    const row=document.querySelector('[data-field="'+field+'"]')
    const target=index==null ? row?.querySelector('input') :
      row?.querySelector('[data-index="'+index+'"]')?.querySelectorAll('input')[['icon','text','url'].indexOf(key)]
    target?.focus()
    row?.scrollIntoView({block:'nearest'})
    return
  }
  const payload=encodePreset(form.value)
  if (payload.min_version && payload.min_version!==state.baseline.min_version) {
    try {
      await ElMessageBox.confirm(t('ops.forceVersion',{version:payload.min_version}),t('ops.review'),{
        type:'warning',confirmButtonText:t('common.save'),cancelButtonText:t('common.cancel')
      })
    } catch { return }
  }
  await state.save(payload)
}
</script>
<style scoped>
.notice-preview { margin-top:10px; border-radius:7px; background:#f1f6ff; color:#345783; display:flex; gap:9px; align-items:flex-start; padding:10px 12px; font-size:13px }
.notice-preview .el-icon { margin-top:4px; flex:none }
.notice-preview span { white-space:pre-line; overflow-wrap:anywhere }
.notice-preview small { margin-left:auto; flex:none; color:var(--muted); font-size:12px }
</style>
