<template>
  <div class="ops-page config-page" :class="{readonly:state.readOnly}">
    <div class="page-header">
      <div>
        <h2>{{ title }}</h2>
        <p class="page-caption" :class="{'unsaved':state.dirty}" aria-live="polite">
          <template v-if="state.dirty">● {{ t('ops.changed') }}</template>
          <template v-else-if="state.stamp">{{ t('ops.refreshAt',{time: new Date(state.stamp).toLocaleString(locale)}) }}</template>
          <template v-else>{{ subtitle }}</template>
        </p>
      </div>
      <el-tag v-if="state.readOnly" type="info">{{ t('ops.readOnly') }}</el-tag>
      <div v-else class="ops-actions">
        <el-button :disabled="!state.dirty || state.saving || state.loading" :icon="RefreshLeft" @click="$emit('reset')">{{ t('common.reset') }}</el-button>
        <el-button type="primary" :icon="Check" :disabled="!state.dirty || state.loading || !!state.error || state.conflict" :loading="state.saving" @click="$emit('save')">{{ saveLabel }}</el-button>
      </div>
    </div>
    <el-alert v-if="state.conflict" :title="t('ops.conflict')" type="warning" show-icon :closable="false">
      <el-button type="primary" link @click="state.load">{{ t('ops.reload') }}</el-button>
    </el-alert>
    <el-result v-if="state.error" icon="warning" :title="t('ops.readError')" :sub-title="state.error">
      <template #extra><el-button @click="state.load">{{ t('ops.retry') }}</el-button></template>
    </el-result>
    <el-skeleton v-else-if="!state.form" :rows="8" animated/>
    <el-form v-else label-position="top" :disabled="state.saving || state.loading" @submit.prevent>
      <slot/>
    </el-form>
  </div>
</template>
<script setup>
import { useI18n } from 'vue-i18n'
import { RefreshLeft, Check } from '@element-plus/icons-vue'
import { computed, provide } from 'vue'
const props=defineProps({state:{type:Object,required:true},title:String,subtitle:String,saveLabel:String})
provide('config-readonly',computed(()=>props.state.readOnly))
defineEmits(['save','reset'])
const { t, locale } = useI18n()
</script>
<style>
.config-page.readonly .field-control { opacity:.82 }
.app-main .config-page { max-width:1240px }
.app-main .config-page .page-header { position:sticky; top:-24px; background:var(--canvas); z-index:8; padding:18px 0 14px; margin-top:-18px; margin-bottom:4px }
.config-page .unsaved { color:#a05d09 }
.config-page .el-card { margin-bottom:18px }
.app-main .config-page .el-card__body { padding:0 20px }
.app-main .config-page .el-card__header { padding:14px 20px; display:flex; align-items:center; justify-content:space-between; gap:12px; flex-wrap:wrap; min-height:60px }
.config-page h3 { display:flex; gap:9px; align-items:center; font-weight:600; font-size:16px; margin:0 }
.config-page h3 .el-icon { color:var(--accent); font-size:18px }
.config-page .el-alert { margin-bottom:14px }
.config-page .el-input, .config-page .el-select { --el-component-size:36px }
.config-page .el-skeleton { padding:28px; background:white; border-radius:12px }
@media(max-width:1100px){.app-main .config-page .page-header{top:-20px}}
@media(max-width:830px) {
  .app-main .config-page .page-header { top:-16px; padding:12px 0; margin-top:-12px; margin-bottom:4px }
  .app-main .config-page .el-card__body { padding:0 16px }
  .app-main .config-page .el-card__header { padding:14px 16px }
  .config-page .page-header .el-button { padding:6px 10px }
  .config-page .page-header .page-caption { font-size:12px }
}
</style>
