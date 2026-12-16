<template>
  <div class="secret-field">
    <el-input :id="'config-'+name" type="password" show-password autocomplete="new-password" :model-value="modelValue"
      :disabled="clear" :maxlength="max" :placeholder="clear ? t('ops.clearing') : stored ? t('ops.leaveSecret') : t('ops.newSecret')"
      @update:model-value="$emit('update:modelValue',$event)"/>
    <el-button v-if="stored" text :type="clear?'primary':'danger'" @click="toggleClear">
      {{ t(clear ? 'ops.undo' : 'ops.clearKey') }}
    </el-button>
  </div>
</template>

<script setup>
import { useI18n } from 'vue-i18n'
const { t }=useI18n()
const props=defineProps({modelValue:String,stored:Boolean,clear:Boolean,name:String,max:{type:Number,default:500}})
const emit=defineEmits(['update:modelValue','update:clear'])
function toggleClear() {
  emit('update:modelValue','')
  emit('update:clear',!props.clear)
}
</script>
<style scoped>
.secret-field { display:grid; grid-template-columns:minmax(0,1fr) 50px; align-items:center; gap:6px; min-width:0 }
.secret-field .el-input { min-width:0 }
.secret-field .el-button { padding:6px 0; width:50px }
</style>
