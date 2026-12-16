<template>
  <div ref="root" class="links">
    <div v-if="modelValue.length" class="labels" aria-hidden="true">
      <span>{{ t('linkEditor.iconCode') }}</span><span>{{ t('linkEditor.displayText') }}</span><span>{{ t('linkEditor.linkUrl') }}</span>
    </div>
    <div v-for="(row,i) in modelValue" :key="i" class="editor-line" :data-index="i">
      <div class="icon-input">
        <span class="glyph" aria-hidden="true">{{ icon(row.icon) }}</span>
        <el-input :model-value="row.icon" :aria-label="t('linkEditor.iconCode')+' '+(i+1)" placeholder="e897"
          maxlength="4" @update:model-value="edit(i,'icon',$event)" />
      </div>
      <el-input :model-value="row.text" :aria-label="t('linkEditor.displayText')+' '+(i+1)" :placeholder="t('linkEditor.displayText')"
        @update:model-value="edit(i,'text',$event)" />
      <el-input class="link-url" :model-value="row.url" :aria-label="t('linkEditor.linkUrl')+' '+(i+1)"
        placeholder="https://" @update:model-value="edit(i,'url',$event)" />
      <div class="link-tools">
        <el-button v-for="action in actions" :key="action.name" text :icon="action.icon" :disabled="action.disabled(i)"
          :title="t(action.name)" :aria-label="t(action.name)+' '+(i+1)" @click="action.run(i)"/>
      </div>
    </div>
    <el-button :icon="Plus" type="primary" plain @click="add">{{ t('linkEditor.addLink') }}</el-button>
  </div>
</template>

<script setup>
import { ref, nextTick } from 'vue'
import { useI18n } from 'vue-i18n'
import { Plus, Delete, ArrowUp, ArrowDown } from '@element-plus/icons-vue'
const {t}=useI18n()
const props=defineProps({modelValue:{type:Array,required:true}})
const emit=defineEmits(['update:modelValue'])
const root=ref()
const actions=[
  {name:'ops.moveUp',icon:ArrowUp,disabled:i=>i===0,run:i=>move(i,-1)},
  {name:'ops.moveDown',icon:ArrowDown,disabled:i=>i===props.modelValue.length-1,run:i=>move(i,1)},
  {name:'common.delete',icon:Delete,disabled:()=>false,run:i=>emit('update:modelValue',props.modelValue.filter((_,n)=>n!==i))}
]
function icon(value) {
  return /^[a-f0-9]{4}$/i.test(value||'') ? String.fromCharCode(parseInt(value,16)) : '·'
}
function edit(index,key,value) {
  emit('update:modelValue',props.modelValue.map((row,i)=>i===index?{...row,[key]:value}:row))
}
function move(index,offset) {
  const rows=props.modelValue.slice()
  rows.splice(index+offset,0,...rows.splice(index,1))
  emit('update:modelValue',rows)
}
async function add() {
  emit('update:modelValue',[...props.modelValue,{icon:'',text:'',url:''}])
  await nextTick()
  root.value.querySelectorAll('.editor-line').item(props.modelValue.length-1)?.querySelectorAll('input')[1]?.focus()
}
</script>

<style scoped>
.links { container-type:inline-size }
.labels,.editor-line { display:grid; grid-template-columns:105px minmax(110px,1fr) minmax(170px,1.6fr) 88px; align-items:center; gap:9px; margin-bottom:10px }
.labels { color:var(--muted); font-size:12px; margin-bottom:7px }
.icon-input,.link-tools { display:flex; align-items:center; min-width:0; gap:4px }
.glyph { width:24px; flex:none; font:18px 'Segoe Fluent Icons','Segoe MDL2 Assets',sans-serif; color:var(--muted) }
.link-tools :deep(.el-button) { padding:5px; width:26px; margin:0 }
.link-tools .el-button:last-child:hover { color:var(--el-color-danger) }
@container (max-width:570px) {
  .labels { display:none }
  .editor-line { grid-template-columns:100px minmax(0,1fr); padding-bottom:10px; border-bottom:1px solid var(--line) }
  .link-url { grid-column:1/-1 }
  .link-tools { grid-column:1/-1; justify-content:flex-end }
  .link-tools :deep(.el-button) { width:40px }
}
</style>
