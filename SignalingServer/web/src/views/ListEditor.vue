<template>
  <div ref="root" class="list-editor">
    <div v-for="(value,index) in modelValue" :key="index" class="list-row">
      <el-input :id="index===0?'config-'+name:undefined" :model-value="value" :placeholder="placeholder" :aria-label="label+' '+(index+1)"
        :class="{'has-error':index===invalidIndex}" @update:model-value="update(index,$event)" @keydown.enter.prevent="add" />
      <el-button :aria-label="t('common.delete')+' '+(index+1)" :title="t('common.delete')" :icon="Delete" text @click="remove(index)" />
    </div>
    <el-button type="primary" plain :icon="Plus" @click="add">{{ addText }}</el-button>
  </div>
</template>
<script setup>
import { nextTick, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import { Plus, Delete } from '@element-plus/icons-vue'

const props=defineProps({modelValue:{type:Array,required:true},name:String,label:String,placeholder:String,addText:String,invalidIndex:Number})
const emit=defineEmits(['update:modelValue'])
const { t }=useI18n()
const root=ref()
async function add() {
  let index=props.modelValue.findIndex(row=>!row.trim())
  if (index===-1) {
    index=props.modelValue.length
    emit('update:modelValue',[...props.modelValue,''])
  }
  await nextTick()
  root.value?.querySelectorAll('input')[index]?.focus()
}
function remove(index) { emit('update:modelValue',props.modelValue.filter((_,i)=>index!==i)) }
function update(index,value) { emit('update:modelValue',props.modelValue.map((row,i)=>index===i?value:row)) }
</script>
<style scoped>
.list-editor { display:grid; justify-items:start; gap:8px }
.list-row { display:grid; width:100%; grid-template-columns:minmax(0,1fr) 50px; align-items:center; gap:6px }
.list-row .el-button { width:50px; padding:0; color:var(--muted) }
.list-row .el-button:hover { color:var(--el-color-danger); background:#fff2f3 }
.has-error :deep(.el-input__wrapper) { box-shadow:inset 0 0 0 1px var(--el-color-danger) }
</style>
