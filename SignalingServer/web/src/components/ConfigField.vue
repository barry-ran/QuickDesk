<template>
  <div class="config-field" :data-field="name">
    <div class="field-label">
      <label :for="'config-'+name">{{ label }}</label>
      <p v-if="hint">{{ hint }}</p>
      <slot name="help" />
    </div>
    <div class="field-control" :inert="locked || undefined">
      <slot/>
      <div v-if="error" class="field-error" role="alert">{{ error }}</div>
    </div>
  </div>
</template>

<script setup>
import { inject } from 'vue'
const locked=inject('config-readonly',false)
defineProps({name:{type:String,required:true},label:String,hint:String,error:String})
</script>
<style>
.config-field { display:grid; grid-template-columns:minmax(200px,30%) minmax(0,1fr); gap:clamp(20px,4vw,56px); padding:21px 0; align-items:start; scroll-margin-top:120px }
.config-field + .config-field { border-top:1px solid var(--line) }
.field-label { min-width:0; padding-top:5px; overflow-wrap:anywhere }
.field-label label { color:var(--ink); font-size:14px; font-weight:600; line-height:1.55 }
.field-label p { margin:6px 0 0; font-size:13px; line-height:1.65; color:var(--muted) }
.field-control { min-width:0; width:100% }
.field-error { margin:6px 0 0; color:var(--el-color-danger); font-size:13px }
@media(max-width:940px) {
  .config-field { grid-template-columns:minmax(0,1fr); gap:10px; padding:16px 0; scroll-margin-top:155px }
  .field-label { padding:0 }
}
</style>
